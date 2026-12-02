internal import Events
internal import Instrumentation
internal import Synchronization

/// What a tracker copy made by ``Tracker/deduplicated(within:by:)`` keeps of the records tracked
/// through it: each identity's first record within one value of a context key.
///
/// The copy carries it with each record it tracks, as it carries its enrichers, for the worker to
/// apply after every enricher: `track` runs nothing of it.
struct Deduplication: Sendable {
    /// Whether to keep `record`, remembering its identity if so.
    let keeps: @Sendable (EventRecord) -> Bool

    /// A filter keeping each identity's first record within one value of `key`, every record
    /// whose context has no value of `key`, and every record whose identity is `nil`.
    init<Key: ServiceContextKey, Identity: Hashable & Sendable>(
        within key: Key.Type,
        by identity: @escaping @Sendable (EventRecord) -> Identity?
    ) where Key.Value: Equatable {
        let seen = SeenIdentities<Key.Value, Identity>()
        keeps = { record in
            guard let group = record.context[Key.self] else { return true }
            // Not judged, and not remembered: a rule written for one event type keeps the others.
            guard let identity = identity(record) else { return true }
            return seen.insert(identity, in: group)
        }
    }
}

/// The identities seen in the latest group: what a ``Deduplication`` and its copies share.
// A class, so every copy of the tracker copy, and its own copies, share one memory of what was
// seen. Behind a Mutex though only a worker calls it, so it is uncontended: a copy can be handed to
// trackers with workers of their own (a never-set view's tracker, resolved as it is used), and a
// lock keeps that safe rather than racing.
private final class SeenIdentities<Group: Equatable & Sendable, Identity: Hashable & Sendable>: Sendable {
    private struct State: Sendable {
        var group: Group?
        var identities: Set<Identity> = []
    }

    private let state = Mutex(State())

    /// Adds `identity` to those seen in `group`, forgetting those of an earlier group first.
    ///
    /// - Returns: Whether `identity` is new to `group`.
    func insert(_ identity: Identity, in group: Group) -> Bool {
        state.withLock { state in
            // Only the latest group is remembered, so the memory holds one group's identities.
            if state.group != group {
                state.group = group
                state.identities = []
            }
            return state.identities.insert(identity).inserted
        }
    }
}
