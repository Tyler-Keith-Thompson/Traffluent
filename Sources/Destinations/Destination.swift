public import Events

/// Where a delivery sends events: a plain sink that records the batches it receives.
///
/// `deliver(to:batchBufferLimit:)` gives each destination its batches in the order the events
/// were tracked, one at a time: the next batch comes once ``receive(_:)`` returns. Batches that
/// arrive meanwhile wait in a buffer of the destination's own, which drops its oldest batch when
/// full, so a destination that falls behind doesn't hold up the others.
/// The delivery reports each batch dropped. Once the destination has caught up, it gets the
/// dropped batch's records that a store keeps, read back from the store, after the newer batches
/// it received meanwhile; those kept in memory only are lost.
///
/// ``receive(_:)`` should return as soon as the batch is somewhere it won't be lost, and honour
/// cancellation: a delivery waits for it before it completes, and cancels it when the delivery is
/// cancelled. Until it returns, this destination's later batches wait in its buffer. A
/// destination handles its own errors (a failed upload, say); the delivery has none to receive.
///
/// When a tracker keeps its records in a store, returning from ``receive(_:)`` is what tells the
/// store a batch arrived: once every destination has returned for it, uncancelled, the store
/// forgets those records. A destination that buffers or retries should return only once the
/// batch is somewhere it won't be lost; a record whose `EventRecord.isRedelivered` is set may
/// have reached it in an earlier run.
///
/// Once the delivery's sequence ends, as a tracker's records do after `Tracker.finish()`, the
/// delivery calls ``finish()`` once, after this destination's last batch, read-back ones
/// included. A destination that queues what it receives, such as a vendor SDK with an upload
/// timer of its own, sends its queue there. A cancelled or failed delivery doesn't call it.
///
/// What a destination receives is narrowed by modifiers rather than by code of its own:
/// ``accepting(_:)`` for the consent categories it serves, ``redactingSensitiveValues()`` and
/// ``droppingCallSite()``. A destination given none receives every record as tracked. Each
/// modifier passes ``finish()`` on to the destination it wraps.
public protocol Destination: Sendable {
    /// Records `batch`.
    ///
    /// - Parameter batch: Records of tracked events, oldest first; never empty.
    func receive(_ batch: [EventRecord]) async

    /// Sends whatever this destination still holds, the delivery's sequence having ended: called
    /// once, after the last ``receive(_:)`` has returned.
    ///
    /// The delivery calls it when its sequence ends, a tracker's records once `Tracker.finish()`
    /// has run, even when no batch came at all. It never overlaps ``receive(_:)``, and the
    /// delivery completes once it returns. A delivery that is cancelled, or whose sequence throws,
    /// doesn't call it, as its sequence hasn't ended: a new delivery, or the same one executed
    /// again, may still hand this destination batches. Executing a finished delivery again calls
    /// it again, after that execution's batches.
    ///
    /// The default does nothing, which suits a destination whose ``receive(_:)`` returns only once
    /// the batch is sent. Implement it to flush a queue the destination keeps, such as a vendor
    /// SDK's. Like ``receive(_:)``, it handles its own errors and should honour cancellation.
    func finish() async
}

extension Destination {
    /// Does nothing: the destination holds nothing once ``receive(_:)`` has returned.
    public func finish() async {}
}
