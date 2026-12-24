internal import DequeModule
internal import Synchronization

/// What readers' streams are still to be sent, in order: values to yield, and ends.
///
/// The owner adds to it while holding the lock that orders its changes, and sends once it has let
/// go of that lock. Yielding to a stream resumes its reader, which waits for the lock the reader's
/// task is cancelled under, and that cancellation runs the stream's termination handler, which
/// takes the owner's lock: yielding while holding it could leave the two threads waiting for each
/// other.
final class Outbox: Sendable {
    fileprivate struct State: Sendable {
        var pending: Deque<@Sendable () -> Void> = []
        /// Whether a call to ``send()`` is running what was added.
        var isSending = false
    }

    // A Mutex of its own, held only to add or take one, never while one runs. Adding takes it
    // inside the owner's lock; nothing takes them the other way around.
    private let state = Mutex(State())

    /// Adds `yield`, to run after everything added before it.
    func add(_ yield: @escaping @Sendable () -> Void) {
        state.withLock { $0.pending.append(yield) }
    }

    /// Runs everything added, in order, one at a time. While another call is doing so it returns
    /// at once, and that call runs what was added since.
    ///
    /// Call it without holding the owner's lock.
    func send() {
        let starts = state.withLock { state in
            guard !state.isSending else { return false }
            state.isSending = true
            return true
        }
        guard starts else { return }
        while let yield = next() {
            yield()
        }
    }

    /// Takes the next to run, or stops sending when there is none: in one lock section, so one
    /// added as this call stops is sent by the call that follows it.
    private func next() -> (@Sendable () -> Void)? {
        state.withLock { state in
            guard let yield = state.pending.popFirst() else {
                state.isSending = false
                return nil
            }
            return yield
        }
    }
}
