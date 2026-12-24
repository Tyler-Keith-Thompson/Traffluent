internal import Foundation
internal import Synchronization

/// The readers of a tracker's ``Tracker/sessions()``: the session its worker reached last, and
/// each reader's stream until it ends.
///
/// The worker and the intake share it, as they share the report queues, so a reader's stream keeps
/// no tracker alive: once every copy of the tracker is gone, the worker ends the streams.
final class SessionObservers: Sendable {
    fileprivate struct State: Sendable {
        /// The identifier of the session the worker reached last, if any, until the app ends it.
        var current: UUID?
        /// Each reader's stream, by registration, until it ends.
        var observers: [Int: AsyncStream<UUID>.Continuation] = [:]
        var nextObserver = 0
        /// Whether the worker has ended: a reader's stream then ends after the current session.
        var ended = false
    }

    // A Mutex rather than an actor: the worker takes it only as it reaches a new session, and a
    // reader only as it starts or ends, each briefly and without waiting, and the worker must not
    // suspend between records. It is also what lets a reader take the current session and register
    // in one section, so a session reached as a reader starts is neither lost nor yielded twice.
    private let state = Mutex(State())

    /// A stream of the current session's identifier, if any, then each new session's.
    func stream() -> AsyncStream<UUID> {
        // Unbounded: only new sessions fill it, a handful a run, and a bounded buffer would drop
        // one a reader must see.
        let (stream, continuation) = AsyncStream.makeStream(of: UUID.self)
        let ended = state.withLock { state in
            if let current = state.current {
                continuation.yield(current)
            }
            guard !state.ended else { return true }
            let id = state.nextObserver
            state.nextObserver += 1
            state.observers[id] = continuation
            // Weak: this object holds the stream's continuation, so a strong capture would keep it
            // alive as long as the reader.
            continuation.onTermination = { [weak self] _ in
                self?.stopObserving(id)
            }
            return false
        }
        // Outside the lock: finishing a stream runs its termination handler, which takes it.
        if ended {
            continuation.finish()
        }
        return stream
    }

    /// Makes `session` the current session and yields it to every reader.
    ///
    /// The worker calls it only when a record's session differs from the one before.
    func reach(_ session: UUID) {
        state.withLock { state in
            state.current = session
            // Under the lock, so a reader starting now gets either the snapshot or the yield.
            for observer in state.observers.values {
                observer.yield(session)
            }
        }
    }

    /// Leaves no current session if it is `session`, which the app ended, so a reader starting
    /// before the next one isn't given it.
    func end(_ session: UUID) {
        state.withLock { state in
            guard state.current == session else { return }
            state.current = nil
        }
    }

    /// Ends every reader's stream, and those of readers to come after the current session.
    func finish() {
        let ended = state.withLock { state in
            state.ended = true
            defer { state.observers = [:] }
            return Array(state.observers.values)
        }
        // Outside the lock: finishing a stream runs its termination handler, which takes it.
        for observer in ended {
            observer.finish()
        }
    }

    /// How many readers' streams are open.
    var observerCount: Int {
        state.withLock { $0.observers.count }
    }

    /// Forgets the reader registered as `id`, whose stream ended.
    private func stopObserving(_ id: Int) {
        state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }
}
