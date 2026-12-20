internal import Events
internal import Persistence

/// Where a tracker's records go once they may be delivered: written to its store, if it has one,
/// then sent to its records.
struct RecordSink: Sendable {
    let subscription: Subscription
    let store: (any RecordStore)?

    /// Writes `record` to the store, unless a store already keeps it, then sends it
    /// with `permit`, the leave of the consent that let it through, if any.
    func send(_ record: EventRecord, permit: DeliveryPermit?) {
        // A tagged record came from the store (recovered from an earlier run), so it is already
        // written; writing it again would deliver it twice.
        var kept = record
        if record.deliveryTag == nil, let store {
            kept = store.append(record)
        }
        // After the store, which returns a record of its own making and never keeps a permit: a
        // record it recovers is gated again.
        kept.deliveryPermit = permit
        subscription.send(kept)
    }
}
