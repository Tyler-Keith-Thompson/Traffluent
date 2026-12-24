internal import Afluent
internal import AsyncQueues
internal import Events
internal import Foundation
internal import Instrumentation
internal import Persistence

/// A tracker's intake and its worker: `track`, `endSession`, `grant` and `deny` only enqueue an
/// entry; the worker, the intake's one consumer, does everything else in the order the entries came.
///
/// The structure keeps a tracker's callers, the main thread included, clear of its work: the
/// intake is private, the worker is the only code that reads it, and nothing a caller can reach
/// runs enrichers, consent, encoding, a store's writes or a reader of ``Tracker/records``.
final class Intake: Sendable {
    /// What a caller hands the worker.
    enum Entry: Sendable {
        /// What `track` captured for a record: the event, its time and call site, the context as
        /// the caller's task held it, the enrichers of the tracker copy that tracked it, which
        /// run before the intake's own, and the copy's deduplications, which run after them. The
        /// worker makes the record, giving it its identifier, so the caller draws no random bytes.
        case track(event: any Event, timestamp: Date, sourceLocation: SourceLocation, context: ServiceContext, enrichers: [Enricher], deduplications: [Deduplication])
        /// What `endSession` captured, in the order of the tracks around it: the caller's context,
        /// and the enrichers of the tracker copy it was called on, one of which may keep sessions.
        case endSession(context: ServiceContext, enrichers: [Enricher])
        /// A consent decision, in the order of the tracks around it.
        case decide(Set<ConsentCategory>, ConsentStatus)
        /// A wait for every entry before it, resumed with `true` once the worker reaches it.
        case flush(CheckedContinuation<Bool, Never>)
    }

    /// What the worker sends the records to, for ``Tracker/records`` to read.
    let subscription: Subscription
    /// The worker's reports of the events it rejected, for ``Tracker/rejectionReports``.
    let rejectionReports: AsyncQueue<RejectionReport>
    /// The worker's reports of the records its samplers dropped, for
    /// ``Tracker/samplingDropReports``.
    let samplingDropReports: AsyncQueue<SamplingDropReport>
    /// Where the worker writes each record, if anywhere, for ``Tracker/store``.
    let store: (any RecordStore)?
    /// The readers of the sessions the worker reaches, for ``Tracker/sessions()``.
    let sessions: SessionObservers
    // An AsyncStream rather than a Mutex-guarded Deque and a hand-written wait: its yield is
    // the O(1) append and wake-up the intake needs, safe from any thread, and it ends with
    // `finish()` after the entries already in it.
    private let entries: AsyncStream<Entry>.Continuation
    private let worker: Task<Void, Never>

    /// An intake whose worker delivers to `store`, if any, gates by `consent`, if any, and samples
    /// with `samplers`, drawing from `samplingSeed`.
    init(store: (any RecordStore)?, consent: Consent?, enrichers: [Enricher], samplers: [Sampler], samplingSeed: UInt64) {
        let (stream, entries) = AsyncStream.makeStream(of: Entry.self)
        let subscription = Subscription()
        // Joined here, before `init` returns, so every decision made from now on reaches this
        // intake, in its order with the tracks.
        let membership = consent?.gate.join(entries)
        let rejections = AsyncQueue<RejectionReport>(name: "a tracker's rejection reports", buffering: .init(adding: RejectionReport.add(_:to:)))
        let samplingDrops = AsyncQueue<SamplingDropReport>(name: "a tracker's sampling drop reports", buffering: .init(adding: SamplingDropReport.add(_:to:)))
        let sessions = SessionObservers()
        let worker = Worker(sink: RecordSink(subscription: subscription, store: store), store: store, enrichers: enrichers, membership: membership, rejections: rejections, samplers: samplers, samplingSeed: samplingSeed, samplingDrops: samplingDrops, sessions: sessions)
        self.subscription = subscription
        self.store = store
        // The queues and the session readers, not the intake, so reading the reports or the
        // sessions keeps no tracker alive; the worker ends them once it ends the records.
        rejectionReports = rejections
        samplingDropReports = samplingDrops
        self.sessions = sessions
        self.entries = entries
        // Detached, so the worker never runs on the actor that made the tracker, typically the
        // main actor, nor inherits the caller's task-locals: it reads only what entries carry.
        // On a utility dispatch queue (Afluent's QueueExecutor) rather than the cooperative pool:
        // a store's write and an enricher block their thread, and the pool has only one thread
        // per core for every task in the process.
        self.worker = Task.detached(executorPreference: .globalQueue(qos: .utility)) {
            await worker.run(stream)
        }
    }

    deinit {
        // Every tracker copy is gone, so nothing more can be tracked: the worker finishes what
        // is queued and ends the records, and the intake keeps nothing alive.
        entries.finish()
    }

    /// Queues `entry` for the worker; `false` once the intake is finished.
    func enqueue(_ entry: Entry) -> Bool {
        if case .terminated = entries.yield(entry) {
            return false
        }
        return true
    }

    /// Waits until the worker has handled every entry queued before the call.
    func flush() async {
        let queued = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if !enqueue(.flush(continuation)) {
                continuation.resume(returning: false)
            }
        }
        if !queued {
            await worker.value
        }
    }

    /// Takes no more entries, then waits for the worker to handle those queued and end.
    func finish() async {
        entries.finish()
        await worker.value
    }
}
