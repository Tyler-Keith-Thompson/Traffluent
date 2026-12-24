import Events
internal import Foundation
import Synchronization

/// The permits of one batch's records, which every destination's hand-over of the batch checks,
/// as does a destination about to send some of it again (``BatchWithdrawal``), so a record whose
/// category was denied meanwhile goes to no further destination and is reported once.
final class BatchConsent: Sendable {
    /// A record a consent let through, less the record: a batch dropped by a full buffer keeps
    /// this while its store keeps the event.
    private struct PermittedRecord {
        let offset: Int
        let category: ConsentCategory
        let timestamp: Date
        let permit: DeliveryPermit
    }

    /// The batch's permitted records, grouped by the consent that let them through: one group,
    /// unless the sequence delivered merges several trackers' records.
    private let groups: [(gate: any DeliveryGate, records: [PermittedRecord])]
    // A Mutex: each destination's task takes it briefly, and only once a record is revoked.
    /// The offsets of the records already reported.
    private let reported = Mutex<Set<Int>>([])

    /// The permits of `batch`'s records, or `nil` when none has one.
    init?(of batch: [EventRecord]) {
        var groups: [(gate: any DeliveryGate, records: [PermittedRecord])] = []
        for (offset, record) in batch.enumerated() {
            guard let permit = record.deliveryPermit else { continue }
            let permitted = PermittedRecord(offset: offset, category: record.consentCategory, timestamp: record.timestamp, permit: permit)
            if let index = groups.firstIndex(where: { $0.gate === permit.gate }) {
                groups[index].records.append(permitted)
            } else {
                groups.append((permit.gate, [permitted]))
            }
        }
        guard !groups.isEmpty else { return nil }
        self.groups = groups
    }

    /// The offsets in the batch of the records whose category has been denied since they were let
    /// through, of those `isAsked` picks, reporting each to its consent the first time any
    /// destination asks.
    func revokedOffsets(where isAsked: (Int) -> Bool = { _ in true }) -> Set<Int> {
        var revoked: Set<Int> = []
        for group in groups {
            let denialCounts = group.gate.denialCounts
            // Most consents are never denied, which costs each hand-over one lock.
            guard !denialCounts.isEmpty else { continue }
            let denied = group.records.filter { denialCounts[$0.category, default: 0] != $0.permit.denialCount && isAsked($0.offset) }
            guard !denied.isEmpty else { continue }
            revoked.formUnion(denied.map(\.offset))
            let unreported = reported.withLock { reported in
                denied.filter { reported.insert($0.offset).inserted }
            }
            if !unreported.isEmpty {
                group.gate.reportDenied(unreported.map { ($0.category, $0.timestamp) })
            }
        }
        return revoked
    }
}
