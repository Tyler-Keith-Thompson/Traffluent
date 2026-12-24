import Events
package import Foundation
import Synchronization

/// Which records of the batch a destination is receiving have had their category denied since:
/// what a destination that sends a batch again asks before each attempt.
///
/// The delivery binds it to the task it calls `receive(_:)` in, until that returns. Consent stays
/// out of destinations (D2): one asks what was withdrawn, and never learns of categories or
/// decisions.
// A task-local rather than a parameter of `receive(_:)`, which would change every destination, or
// a cancellation of the task: a destination that ignores cancellation, or has sent part of the
// batch, would get the records still granted a second time.
// Package-wide: a destination elsewhere that follows decisions has `Consent.statuses(of:)`.
package final class BatchWithdrawal: Sendable {
    /// The withdrawal of the batch being received; `nil` when no consent gated any of it.
    @TaskLocal package static var current: BatchWithdrawal?

    private struct Batch {
        let consent: BatchConsent
        /// The identifier of the record at an offset in the batch, if the destination was handed
        /// it.
        let identifier: @Sendable (Int) -> UUID?
    }

    // Emptied once the batch is received, rather than a value: a task the destination starts
    // copies the task-local for as long as it runs, and would keep the consent, whose drop
    // reports end once it is gone, and the batch. A Mutex, as such a task may ask meanwhile.
    private let batch: Mutex<Batch?>

    /// The withdrawal of the records `consent` holds the permits of, each named by `identifier`.
    init(consent: BatchConsent, identifier: @escaping @Sendable (Int) -> UUID?) {
        batch = Mutex(Batch(consent: consent, identifier: identifier))
    }

    /// Runs `receive`, a destination's receiving of a batch, with `withdrawal` as ``current``, and
    /// lets go of the batch and its consent once it returns.
    nonisolated(nonsending) static func bind(_ withdrawal: BatchWithdrawal?, whileReceiving receive: nonisolated(nonsending) () async -> Void) async {
        await $current.withValue(withdrawal, operation: receive)
        withdrawal?.batch.withLock { $0 = nil }
    }

    /// The records among `recordIDs` whose category has been denied since they were let through,
    /// reporting each to its consent the first time any destination asks; none once the batch is
    /// received.
    ///
    /// Ask only about records that are about to be sent: one denied after it arrived was
    /// delivered, and isn't a drop.
    package func withdrawnRecords(among recordIDs: [UUID]) -> Set<UUID> {
        guard let batch = batch.withLock({ $0 }) else { return [] }
        let asked = Set(recordIDs)
        let revoked = batch.consent.revokedOffsets { offset in
            batch.identifier(offset).map(asked.contains) ?? false
        }
        return Set(revoked.compactMap(batch.identifier))
    }
}
