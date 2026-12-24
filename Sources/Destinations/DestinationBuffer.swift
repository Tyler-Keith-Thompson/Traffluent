import DequeModule
import Events
internal import Foundation
import Instrumentation
import Logging
import Synchronization

/// One destination's side of a delivery: the batches waiting while it receives an earlier one,
/// and the batches its full buffer dropped whose records a store keeps, to hand it again once it
/// has caught up.
final class DestinationBuffer: Sendable {
    private struct State {
        /// Deliveries yielded to the stream and not yet taken from it. Counted in the same lock
        /// as the yield and any drop it makes, so at 0 the stream is empty: the destination has
        /// caught up.
        var waitingCount = 0
        /// The batches the stream dropped that a store keeps records of, oldest first; at most
        /// `droppedLimit`.
        var dropped: Deque<DroppedBatch> = []
        /// Whether the delivery's sequence ended without throwing, so the destination is finished
        /// after its last batch unless cancelled; set before the stream ends, so the
        /// destination's task sees it once it has.
        var sequenceEnded = false
    }

    /// What a yield dropped: the batch, for its report, and any dropped batch the bound on
    /// `State.dropped` discarded to make room.
    private struct Drop {
        let batch: OutgoingBatch
        let discarded: DroppedBatch?
    }

    private let destination: any Destination
    private let index: Int
    private let limit: Int
    /// How many dropped batches are kept to read back: ten buffers' worth. Past it the oldest is
    /// discarded, left in its store for a later launch, so a destination that never catches up
    /// doesn't grow this without a bound.
    private let droppedLimit: Int
    private let deliveries: AsyncStream<OutgoingBatch>
    private let buffer: AsyncStream<OutgoingBatch>.Continuation
    private let reporter: BufferDropReporter
    // A Mutex rather than an actor: the delivery's loop and the destination's task each take it
    // briefly, synchronously, once per batch, and nothing waits while holding it. The yield runs
    // inside it, which is safe as AsyncStream's yield never suspends or calls back.
    private let state = Mutex(State())

    private static let logger = Logger(label: "Destinations.DestinationBuffer")

    /// The buffer of `destination`, at `index` among the delivery's destinations, holding up to
    /// `limit` waiting batches and reporting each it drops to `reporter`.
    init(destination: any Destination, index: Int, limit: Int, reporter: BufferDropReporter) {
        self.destination = destination
        self.index = index
        self.limit = limit
        droppedLimit = limit <= Int.max / 10 ? limit * 10 : Int.max
        self.reporter = reporter
        // Dropping the oldest batch when a destination falls behind keeps memory bounded and
        // favours recent events, which the destination is likelier still to need; a slow or stuck
        // destination loses its backlog rather than holding up the others, and a store's records
        // in it are read back later rather than held here. AsyncStream, rather than an Afluent
        // subject or `share()`, because those buffer each subscriber without a bound and have no
        // drop-oldest policy.
        (deliveries, buffer) = AsyncStream.makeStream(of: OutgoingBatch.self, bufferingPolicy: .bufferingNewest(limit))
    }

    /// Adds `delivery` to the waiting batches, dropping the oldest when `limit` are waiting.
    func yield(_ delivery: OutgoingBatch) {
        let drop: Drop? = state.withLock { state in
            state.waitingCount += 1
            guard case .dropped(let oldest) = buffer.yield(delivery) else { return nil }
            state.waitingCount -= 1
            guard let dropped = DroppedBatch(oldest) else { return Drop(batch: oldest, discarded: nil) }
            state.dropped.append(dropped)
            let discarded = state.dropped.count > droppedLimit ? state.dropped.removeFirst() : nil
            return Drop(batch: oldest, discarded: discarded)
        }
        guard let drop else { return }
        report(drop.batch)
        if let discarded = drop.discarded {
            Self.logger.notice("Destination \(index) has more than \(droppedLimit) dropped batches waiting to be read back, so the oldest one's \(discarded.records.count) stored records are left in the store for a later launch")
        }
    }

    /// Ends the waiting batches, the delivery's sequence having ended: ``run()`` finishes the
    /// destination once it has received them, then returns.
    func finish() {
        state.withLock { $0.sequenceEnded = true }
        buffer.finish()
    }

    /// Ends the waiting batches without finishing the destination, as the delivery failed or was
    /// cancelled: ``run()`` returns once the destination has received them.
    func close() {
        buffer.finish()
    }

    /// Hands the destination each waiting batch in turn, and the dropped ones whenever it has
    /// caught up, until ``finish()`` or ``close()`` and the last of them, or until cancelled;
    /// after ``finish()``, then finishes the destination.
    func run() async {
        for await delivery in deliveries {
            state.withLock { $0.waitingCount -= 1 }
            // Checked here, as late as it can be, so a denial also stops what waited in a batch or
            // in this buffer. What it leaves out counts as received, so its store forgets it.
            let permitted = delivery.permittedRecords()
            if !permitted.isEmpty {
                // Bound for a destination that keeps sending the batch, so a denial made while it
                // does also stops its later attempts.
                await BatchWithdrawal.bind(delivery.withdrawal) {
                    await destination.receive(permitted)
                }
            }
            // A receive that returned because the delivery was cancelled may not have delivered
            // the batch, so its store keeps the records.
            guard !Task.isCancelled else { return }
            delivery.acknowledgement?.received()
            guard await redeliverWhileCaughtUp() else { return }
        }
        // The stream ended. Every drop was counted with its yield, so the loop has already read
        // them back; the read-back only makes sure, as nothing else would. Only a sequence that
        // ended, uncancelled, finishes the destination: after a failure or a cancellation another
        // delivery, or a retry of this one, may still hand it batches, which a finish would
        // come before.
        guard !Task.isCancelled, await redeliverWhileCaughtUp(), state.withLock({ $0.sequenceEnded }) else { return }
        await destination.finish()
    }

    /// Reads back and hands the destination each dropped batch, one at a time, for as long as it
    /// has caught up; `false` when the delivery was cancelled.
    private func redeliverWhileCaughtUp() async -> Bool {
        while let dropped = droppedOnceCaughtUp() {
            // Cancelled, the batch taken is left unacknowledged, in its store.
            guard !Task.isCancelled else { return false }
            let read = dropped.readBack()
            if !read.records.isEmpty {
                await BatchWithdrawal.bind(dropped.withdrawal(of: read)) {
                    await destination.receive(read.records)
                }
                guard !Task.isCancelled else { return false }
            }
            dropped.acknowledgement.received(keeping: read.kept)
        }
        return true
    }

    /// The oldest dropped batch, taken out of the state, when the destination has caught up and
    /// there is one; `nil` otherwise.
    private func droppedOnceCaughtUp() -> DroppedBatch? {
        state.withLock { state in
            guard state.waitingCount == 0 else { return nil }
            return state.dropped.popFirst()
        }
    }

    /// Reports and logs the buffer's drop of `dropped`.
    private func report(_ dropped: OutgoingBatch) {
        let stored = dropped.batch.count { $0.deliveryTag != nil }
        let report = BufferDropReport(
            destinationIndex: index,
            recordCount: dropped.batch.count,
            timestamps: dropped.timestamps,
            storedRecordCount: stored
        )
        let lost = dropped.batch.count - stored
        if lost == 0 {
            Self.logger.notice("Destination \(index)'s full buffer dropped a batch of \(stored) stored records, to be read back from the store once it catches up")
        } else {
            let readBack = stored == 0 ? "" : "; the other \(stored), stored, are read back once it catches up"
            Self.logger.error("Destination \(index)'s full buffer dropped a batch, losing \(lost) of its \(dropped.batch.count) records, kept in memory only\(readBack)")
        }
        reporter.report(report)
    }
}

/// A batch a destination's full buffer dropped, as kept to hand that destination again: where a
/// store keeps each of its stored records, and what the delivery must restore of each.
struct DroppedBatch: Sendable {
    /// A record of the batch a store keeps, less what the store keeps of it.
    struct StoredRecord: Sendable {
        /// The record's place in the batch, which its permit is kept by.
        let offset: Int
        let tag: DeliveryTag
        let isRedelivered: Bool
        let revealsSensitiveValues: Bool
        // Kept here, as no store keeps a record's context; small beside the event, which is
        // read back.
        let context: ServiceContext
    }

    /// One dropped batch's records as read back.
    struct ReadBatch {
        /// The records its stores returned, in batch order, as they were when the buffer dropped
        /// them, less those denied since they were let through.
        var records: [EventRecord] = []
        /// The identifier of each of `records`, by its offset in the batch as it was dropped.
        var identifiers: [Int: UUID] = [:]
        /// The positions of the records read back, denied ones included so their store forgets
        /// them, by the identity of the store keeping them.
        var kept: [ObjectIdentifier: Set<UInt64>] = [:]
    }

    /// The batch's stored records, in batch order.
    let records: [StoredRecord]
    /// The acknowledgement the batch counts towards.
    let acknowledgement: BatchAcknowledgement
    /// The permits of the batch's records, or `nil` when no consent gated any.
    let consent: BatchConsent?

    /// `delivery`, dropped, or `nil` when no store keeps any of its records.
    init?(_ delivery: OutgoingBatch) {
        guard let acknowledgement = delivery.acknowledgement else { return nil }
        records = delivery.batch.enumerated().compactMap { offset, record in
            record.deliveryTag.map { tag in
                StoredRecord(offset: offset, tag: tag, isRedelivered: record.isRedelivered, revealsSensitiveValues: record.revealsSensitiveValues, context: record.context)
            }
        }
        self.acknowledgement = acknowledgement
        consent = delivery.consent
    }

    /// The batch's records its stores still keep, read back with one read per store.
    func readBack() -> ReadBatch {
        var returned: [ObjectIdentifier: [UInt64: EventRecord]] = [:]
        for store in BatchAcknowledgement.positionsByStore(of: records.map(\.tag)) {
            let tagged = store.acknowledger.records(at: store.positions).compactMap { record in
                // Only the store asked, so a record tagged with another's can't stand in for one.
                record.deliveryTag.flatMap { $0.acknowledger === store.acknowledger ? ($0.position, record) : nil }
            }
            returned[ObjectIdentifier(store.acknowledger)] = Dictionary(tagged) { first, _ in first }
        }
        // After the read, so a denial made during it counts.
        let revoked = consent?.revokedOffsets() ?? []
        var read = ReadBatch()
        for stored in records {
            let store = ObjectIdentifier(stored.tag.acknowledger)
            guard var record = returned[store]?[stored.tag.position] else { continue }
            read.kept[store, default: []].insert(stored.tag.position)
            guard !revoked.contains(stored.offset) else { continue }
            record.isRedelivered = stored.isRedelivered
            record.revealsSensitiveValues = stored.revealsSensitiveValues
            record.context = stored.context
            read.records.append(record)
            read.identifiers[stored.offset] = record.id
        }
        return read
    }

    /// What tells a destination which of `read`'s records are denied while it receives them;
    /// `nil` when no consent gated the batch.
    func withdrawal(of read: ReadBatch) -> BatchWithdrawal? {
        consent.map { consent in
            BatchWithdrawal(consent: consent) { [identifiers = read.identifiers] in identifiers[$0] }
        }
    }
}
