internal import AsyncQueues
internal import DequeModule
internal import Events
internal import Foundation
internal import Synchronization

/// What a ``Consent`` shares between its copies and the trackers given it: each category's
/// status, the intakes decisions go to, the readers of its decisions, the records held while
/// undecided, and the drop reports.
///
/// A decision only records the status and queues it on each tracker's intake; each tracker's
/// worker releases or drops its own held records once it reaches the decision.
final class ConsentGate: Sendable {
    /// A record waiting for its category to be decided, with the tracker it belongs to.
    fileprivate struct Held: Sendable {
        let record: EventRecord
        /// Its tracker's ``Membership/id``: an identity, not a reference, so a hold keeps no
        /// tracker's records alive.
        let member: Int
    }

    fileprivate struct State: Sendable {
        var decisions: ConsentDecisions
        /// The intake of each tracker given this consent, by membership.
        var intakes: [Int: AsyncStream<Intake.Entry>.Continuation] = [:]
        var nextMember = 0
        // A Deque: the hold drops its oldest record on every track once it is full, which an
        // Array would make O(n).
        /// Records held in memory only, bounded by `heldRecordLimit`.
        var held: Deque<Held> = []
        /// Records a store recovered, held outside the bound: the store keeps them, so memory
        /// running short is no reason to drop them.
        var stored: [Held] = []
        /// Each reader of ``Consent/statuses(of:)`` and ``Consent/decisions()``, by registration,
        /// until its stream ends.
        var observers: [Int: Observer] = [:]
        var nextObserver = 0
        /// Whether every tracker given this consent has finished, with none joined since: a
        /// reader's stream then ends after the current statuses.
        var trackersFinished = false
    }

    /// A reader of the decisions: one category's statuses, or every category's decisions.
    fileprivate enum Observer: Sendable {
        case category(ConsentCategory, AsyncStream<ConsentStatus>.Continuation)
        case all(AsyncStream<ConsentDecision>.Continuation)

        /// Yields each of `decisions` this reader reads, in order.
        func yield(_ decisions: [ConsentDecision]) {
            switch self {
            case .category(let category, let continuation):
                for decision in decisions where decision.category == category {
                    continuation.yield(decision.status)
                }
            case .all(let continuation):
                for decision in decisions {
                    continuation.yield(decision)
                }
            }
        }

        /// Calls `handler` once the reader's stream ends: finished, cancelled or let go.
        func onTermination(_ handler: @escaping @Sendable () -> Void) {
            switch self {
            case .category(_, let continuation):
                continuation.onTermination = { _ in handler() }
            case .all(let continuation):
                continuation.onTermination = { _ in handler() }
            }
        }

        /// Ends the reader's stream after what it has yielded.
        func finish() {
            switch self {
            case .category(_, let continuation):
                continuation.finish()
            case .all(let continuation):
                continuation.finish()
            }
        }
    }

    // A Mutex rather than an actor: a decision, a tracker joining and each worker take it
    // synchronously and briefly, and nothing waits or writes to a store while holding it.
    private let state: Mutex<State>
    /// What the readers' streams are still to be sent, added under the lock and sent outside it.
    private let outbox = Outbox()
    private let heldRecordLimit: Int
    // The queue alone, not the gate, so the reports end once the consent is gone.
    let dropReports = AsyncQueue<ConsentDropReport>(name: "a consent's drop reports", buffering: .init(adding: ConsentDropReport.add(_:to:)))

    init(statuses: [ConsentCategory: ConsentStatus], heldRecordLimit: Int) {
        state = Mutex(State(decisions: ConsentDecisions(statuses: statuses)))
        self.heldRecordLimit = heldRecordLimit
    }

    deinit {
        dropReports.finish()
        let observers = state.withLock { state in
            defer { state.observers = [:] }
            return state.observers.values
        }
        // Through the outbox: a decision's thread may still be sending from it.
        for observer in observers {
            outbox.add { observer.finish() }
        }
        outbox.send()
    }

    func status(of category: ConsentCategory) -> ConsentStatus {
        state.withLock { $0.decisions.status(of: category) }
    }

    var heldRecordCount: Int {
        state.withLock { $0.held.count + $0.stored.count }
    }

    /// Sets each of `categories` to `status`, queues the decision on every tracker's intake, and
    /// yields each category it changes to every reader of that category.
    func decide(_ categories: [ConsentCategory], _ status: ConsentStatus) {
        let decided = Set(categories)
        state.withLock { state in
            // Sorted by name, so a reader of every category sees one decision's changes in an
            // order that doesn't hang on a set's.
            let changes = decided
                .filter { state.decisions.status(of: $0) != status }
                .sorted { $0.name < $1.name }
                .map { ConsentDecision(category: $0, status: status) }
            state.decisions.decide(decided, status)
            // Under the lock, so every intake and reader gets the decisions in one order, and a
            // tracker joining or a reader starting gets either the status or the decision, never
            // neither. A reader's are only added to the outbox here: see Outbox. An intake has no
            // termination handler, so yielding to it here waits for nothing that needs the lock.
            for intake in state.intakes.values {
                intake.yield(.decide(decided, status))
            }
            for observer in state.observers.values {
                outbox.add { observer.yield(changes) }
            }
        }
        outbox.send()
    }

    /// A stream of `category`'s status now, then each change to it.
    func statuses(of category: ConsentCategory) -> AsyncStream<ConsentStatus> {
        // Unbounded, as decisions() is: only the user's decisions fill it, a handful a run, and a
        // bounded buffer would drop a change a reader must see in order. An AsyncStream per reader
        // rather than Afluent's CurrentValueSubject: above all, a subject can't take the
        // current-status snapshot and register the reader under the Mutex that orders the
        // trackers' intakes, and that one lock section is what keeps a decision made as a reader
        // starts from being lost or yielded twice to it. Its iteration also throws, and its type
        // would put Afluent in this module's public API.
        let (stream, continuation) = AsyncStream.makeStream(of: ConsentStatus.self)
        observe(.category(category, continuation)) { statuses in
            [ConsentDecision(category: category, status: statuses[category, default: .undecided])]
        }
        return stream
    }

    /// A stream of every decided category's status now, by name, then each change to any.
    func decisions() -> AsyncStream<ConsentDecision> {
        let (stream, continuation) = AsyncStream.makeStream(of: ConsentDecision.self)
        observe(.all(continuation)) { statuses in
            statuses
                .filter { $0.value != .undecided }
                .sorted { $0.key.name < $1.key.name }
                .map { ConsentDecision(category: $0.key, status: $0.value) }
        }
        return stream
    }

    /// How many readers' streams are open.
    var observerCount: Int {
        state.withLock { $0.observers.count }
    }

    /// Yields `current`'s decisions to `observer`, then registers it for each later change until
    /// its stream ends; once every tracker has finished, ends its stream instead.
    private func observe(_ observer: Observer, startingWith current: ([ConsentCategory: ConsentStatus]) -> [ConsentDecision]) {
        state.withLock { state in
            let decisions = current(state.decisions.statuses)
            outbox.add { observer.yield(decisions) }
            guard !state.trackersFinished else {
                outbox.add { observer.finish() }
                return
            }
            let id = state.nextObserver
            state.nextObserver += 1
            state.observers[id] = observer
            // Weak: the gate holds the stream's continuation, so a strong capture would keep the
            // gate alive as long as the reader.
            observer.onTermination { [weak self] in
                self?.stopObserving(id)
            }
        }
        outbox.send()
    }

    /// Forgets the reader registered as `id`, whose stream ended.
    private func stopObserving(_ id: Int) {
        state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }

    /// Makes `intake` receive every decision from now on.
    ///
    /// - Returns: The membership, holding the decisions made so far.
    func join(_ intake: AsyncStream<Intake.Entry>.Continuation) -> Membership {
        state.withLock { state in
            let id = state.nextMember
            state.nextMember += 1
            state.intakes[id] = intake
            state.trackersFinished = false
            return Membership(gate: self, id: id, decisions: state.decisions)
        }
    }
}

extension ConsentGate {
    /// A tracker's place in a consent, which its worker holds and releases records through.
    struct Membership: Sendable {
        let gate: ConsentGate
        let id: Int
        /// The decisions made when the tracker joined.
        let decisions: ConsentDecisions

        /// The leave to deliver a record of `category` let through after `decisions`, revoked by
        /// any denial of it they don't count.
        func permit(for category: ConsentCategory, after decisions: ConsentDecisions) -> DeliveryPermit {
            DeliveryPermit(gate: gate, denialCount: decisions.denialCounts[category, default: 0])
        }

        /// Holds `record`, returning the record dropped for room, if any: the oldest held in
        /// memory only, which may be `record` itself.
        func hold(_ record: EventRecord) -> EventRecord? {
            gate.hold(Held(record: record, member: id))
        }

        /// Takes this tracker's held records of `categories`, in the order they were held.
        func release(_ categories: Set<ConsentCategory>) -> [EventRecord] {
            gate.take(from: id) { categories.contains($0.consentCategory) }
        }

        /// Stops receiving decisions and lets go of this tracker's held records: one a store
        /// keeps stays there for a later launch; one held in memory only is dropped and
        /// reported. The last tracker to leave ends every reader's stream of the decisions.
        func leave() {
            gate.state.withLock { state in
                _ = state.intakes.removeValue(forKey: id)
                guard state.intakes.isEmpty else { return }
                state.trackersFinished = true
                for observer in state.observers.values {
                    gate.outbox.add { observer.finish() }
                }
                state.observers = [:]
            }
            gate.outbox.send()
            var dropped = DroppedRecords()
            let released = gate.take(from: id) { _ in true }
            for record in released where record.deliveryTag == nil {
                dropped.add(record)
            }
            if let timestamps = dropped.timestamps {
                report([.finishedUndecided(recordCount: dropped.count, timestamps: timestamps)])
            }
        }

        /// Reports each of `reports` on ``Consent/dropReports``.
        func report(_ reports: [ConsentDropReport]) {
            for report in reports {
                gate.dropReports.enqueue(report)
            }
        }
    }

    /// Adds `held` to the hold, returning the record dropped to make room, if any.
    fileprivate func hold(_ held: Held) -> EventRecord? {
        state.withLock { state in
            guard held.record.deliveryTag == nil else {
                state.stored.append(held)
                return nil
            }
            guard heldRecordLimit > 0 else { return held.record }
            var dropped: EventRecord?
            if state.held.count == heldRecordLimit {
                dropped = state.held.removeFirst().record
            }
            state.held.append(held)
            return dropped
        }
    }

    /// Removes the records held for `member` that match `isTaken`: those a store recovered,
    /// which were tracked before any held in memory only, then the others, each in order.
    fileprivate func take(from member: Int, where isTaken: (EventRecord) -> Bool) -> [EventRecord] {
        state.withLock { state in
            var taken: [EventRecord] = []
            state.stored.removeAll { held in
                guard held.member == member, isTaken(held.record) else { return false }
                taken.append(held.record)
                return true
            }
            state.held.removeAll { held in
                guard held.member == member, isTaken(held.record) else { return false }
                taken.append(held.record)
                return true
            }
            return taken
        }
    }
}

extension ConsentGate: DeliveryGate {
    var denialCounts: [ConsentCategory: Int] {
        state.withLock { $0.decisions.denialCounts }
    }

    func reportDenied(_ records: [(category: ConsentCategory, timestamp: Date)]) {
        var denied = DroppedRecordsByCategory()
        for record in records {
            denied.add(record.category, trackedAt: record.timestamp)
        }
        for report in denied.reports {
            dropReports.enqueue(report)
        }
    }
}
