internal import AsyncQueues
internal import Events
internal import Foundation
internal import Instrumentation
import Logging
internal import Persistence

/// The one consumer of a tracker's ``Intake``: it validates, enriches, samples, gates, writes and
/// publishes each record, in the order the entries came, off the threads that tracked them.
struct Worker: Sendable {
    let sink: RecordSink
    let store: (any RecordStore)?
    let enrichers: [Enricher]
    let membership: ConsentGate.Membership?
    let rejections: AsyncQueue<RejectionReport>
    let samplers: [Sampler]
    let samplingSeed: UInt64
    let samplingDrops: AsyncQueue<SamplingDropReport>
    let sessions: SessionObservers

    private static let logger = Logger(label: "Trackers.Worker")

    /// Delivers what `store` kept from earlier runs, then handles each entry until the intake
    /// ends, then lets go of what the consent holds for this tracker and ends the records.
    func run(_ entries: AsyncStream<Intake.Entry>) async {
        // The worker's own view of the decisions, changed only as it reaches each one, so a
        // record is gated by the decisions made before it was tracked, never by a later one.
        var decisions = membership?.decisions ?? ConsentDecisions()
        // The worker's alone, changed one record at a time in the order they were tracked, so
        // the decisions follow from the seed and that order.
        var sampling = SamplingStage(samplers: samplers, seed: samplingSeed)
        // The session of the last tracked record that had one, so the readers are told of a
        // session once, as the worker reaches its first record, without a lock per record.
        var session: UUID?
        if let store {
            // Validated again: a constraint added since a record was written may reject it, and the
            // store then forgets it, as it was dropped on purpose.
            var admitted: [EventRecord] = []
            var rejected: [EventRecord] = []
            for record in store.takeRecoveredRecords().map(\.revealingSensitiveValues) {
                if rejects(record) {
                    rejected.append(record)
                } else {
                    admitted.append(record)
                }
            }
            forget(rejected)
            admit(admitted, after: decisions)
        }
        for await entry in entries {
            switch entry {
            case .track(let event, let timestamp, let sourceLocation, let context, let scopedEnrichers, let deduplications):
                // The identifier is drawn here rather than in `track`, which only accepts (D5):
                // nothing reads a record before the worker reaches it, so it is the same
                // identifier from the store to every destination and redelivery.
                let record = EventRecord(id: UUID(), event: event, timestamp: timestamp, sourceLocation: sourceLocation, context: context)
                // First, so an invalid event is never enriched, held, written or delivered.
                guard !rejects(record) else { continue }
                var enriched: [EventRecord] = []
                enrich(record, scopedEnrichers, from: 0, into: &enriched)
                // Before the deduplications and the samplers, so a session whose records are all
                // dropped still counts: the record joined it. Records a store recovered never
                // reach this, so an earlier run's session isn't taken for a new one.
                reach(enriched, from: &session)
                // After every enricher, so a record is deduplicated within the session it joins.
                deduplicate(&enriched, by: deduplications, after: decisions)
                // After the enrichers, whose keys (a session's) a sampler reads, and before the
                // consent and the store, so a sampled-out record is never held or written.
                admit(sample(enriched, with: &sampling), after: decisions)
            case .endSession(let context, let scopedEnrichers):
                admit(sample(endSession(in: context, scopedEnrichers), with: &sampling), after: decisions)
            case .decide(let categories, let status):
                decisions.decide(categories, status)
                release(categories, status, after: decisions)
            case .flush(let continuation):
                continuation.resume(returning: true)
            }
        }
        membership?.leave()
        sink.subscription.finish()
        rejections.finish()
        samplingDrops.finish()
        sessions.finish()
    }
}

extension Worker {
    /// Appends `record` to `enriched` as the enrichers from `stage` on leave it, after the records
    /// they add before it, each enriched by the enrichers after the one that added it and
    /// checked as a tracked record is.
    ///
    /// The stages are the copy's enrichers, then the tracker's: the copy's stand in for the
    /// caller's context, so they run first and the tracker's see what they set.
    fileprivate func enrich(_ record: EventRecord, _ scopedEnrichers: [Enricher], from stage: Int, into enriched: inout [EventRecord]) {
        var record = record
        for index in stage ..< scopedEnrichers.count + enrichers.count {
            let enricher = index < scopedEnrichers.count ? scopedEnrichers[index] : enrichers[index - scopedEnrichers.count]
            for added in enricher(&record) where !rejects(added) {
                enrich(added, scopedEnrichers, from: index + 1, into: &enriched)
            }
        }
        record.revealsSensitiveValues = true
        enriched.append(record)
    }

    /// Whether `record`'s event breaks a constraint, reporting it if so.
    fileprivate func rejects(_ record: EventRecord) -> Bool {
        guard let violation = record.event.constraintViolation() else { return false }
        let name = type(of: record.event).name
        #if DEBUG
        // At error in debug builds only: a release build reports it on rejectionReports alone,
        // and the property's value is never logged.
        Self.logger.error("Rejected \(name) tracked at \(record.sourceLocation.map { "\($0.fileID):\($0.line)" } ?? "an unknown call site"): \(violation)")
        #endif
        rejections.enqueue(RejectionReport(eventName: name, violation: violation, recordCount: 1, timestamps: record.timestamp ... record.timestamp))
        return true
    }
}

extension Worker {
    /// Ends the session of each enricher that keeps one, and returns the records that mark the
    /// ends, each enriched by the enrichers that keep no sessions, before and after its own.
    fileprivate func endSession(in context: ServiceContext, _ scopedEnrichers: [Enricher]) -> [EventRecord] {
        let stages = scopedEnrichers + enrichers
        var enriched: [EventRecord] = []
        for (index, enricher) in stages.enumerated() {
            guard let ended = enricher.endSession(in: context) else { continue }
            sessions.end(ended.id)
            guard var record = ended.record else { continue }
            // No record passed through the enrichers before this one on its way here, so they run
            // on the end itself. One that adds records keeps sessions of its own: an end isn't an
            // event of those, and would start one that no event joined.
            for (position, other) in stages.enumerated() {
                if position == index {
                    record.context[SessionKey.self] = ended.id
                } else if !other.addsRecords {
                    _ = other(&record)
                }
            }
            record.revealsSensitiveValues = true
            enriched.append(record)
        }
        return enriched
    }

    /// Tells the session readers of each session among `records` that differs from `session`, the
    /// one reached before them, in order, making it the one reached.
    fileprivate func reach(_ records: [EventRecord], from session: inout UUID?) {
        for record in records {
            guard let key = record.context[SessionKey.self], key != session else { continue }
            session = key
            sessions.reach(key)
        }
    }

    /// Removes the tracked record from `records` unless every one of `deduplications` keeps it,
    /// or its category is denied in `decisions`.
    ///
    /// The tracked record is the last of `records`; those before it are what enrichers added,
    /// which no deduplication applies to.
    fileprivate func deduplicate(_ records: inout [EventRecord], by deduplications: [Deduplication], after decisions: ConsentDecisions) {
        guard let tracked = records.last else { return }
        // Not judged: the consent drops it as never collected, so remembering it would drop the
        // same event tracked after a grant. A held record is judged, as it may still be delivered.
        guard decisions.status(of: tracked.consentCategory) != .denied else { return }
        // In order, stopping at the first that drops it, so a later one doesn't remember an
        // identity whose record an earlier one dropped.
        for deduplication in deduplications where !deduplication.keeps(tracked) {
            records.removeLast()
            return
        }
    }
}

extension Worker {
    /// The records of `records` that `sampling` keeps, in order, each stamped with its rate;
    /// each one dropped is reported.
    fileprivate func sample(_ records: [EventRecord], with sampling: inout SamplingStage) -> [EventRecord] {
        // A tracker without samplers, most of them, pays nothing for the stage: not even the
        // allocation of the kept records' array.
        guard !sampling.isEmpty else { return records }
        var kept: [EventRecord] = []
        kept.reserveCapacity(records.count)
        for var record in records {
            if sampling.keeps(&record) {
                kept.append(record)
            } else {
                samplingDrops.enqueue(SamplingDropReport(eventName: record.name, recordCount: 1, timestamps: record.timestamp ... record.timestamp))
            }
        }
        return kept
    }
}

extension Worker {
    /// Sends each of `records` on, holds it or drops it, by its category's status in `decisions`.
    fileprivate func admit(_ records: [EventRecord], after decisions: ConsentDecisions) {
        guard let membership else {
            records.forEach { sink.send($0, permit: nil) }
            return
        }
        var denied = DroppedRecordsByCategory()
        var forgotten: [EventRecord] = []
        var overflow = DroppedRecords()
        for record in records {
            let category = record.consentCategory
            switch decisions.status(of: category) {
            case .granted:
                sink.send(record, permit: membership.permit(for: category, after: decisions))
            case .denied:
                // An event tracked while denied was never collected; one a store kept from an
                // earlier run was, so its drop is reported and the store forgets it.
                guard record.deliveryTag != nil else { continue }
                denied.add(record)
                forgotten.append(record)
            case .undecided:
                if let dropped = membership.hold(record) {
                    overflow.add(dropped)
                }
            }
        }
        membership.report(denied.reports)
        if let timestamps = overflow.timestamps {
            membership.report([.heldRecordLimit(recordCount: overflow.count, timestamps: timestamps)])
        }
        forget(forgotten)
    }

    /// Delivers or drops what the consent holds of `categories` for this tracker, now `status` in
    /// `decisions`.
    fileprivate func release(_ categories: Set<ConsentCategory>, _ status: ConsentStatus, after decisions: ConsentDecisions) {
        guard let membership else { return }
        let released = membership.release(categories)
        switch status {
        case .granted:
            // Outside the consent's lock, on this worker: a store's writes block no tracker,
            // and nothing tracked after the decision is handled before these.
            for record in released {
                sink.send(record, permit: membership.permit(for: record.consentCategory, after: decisions))
            }
        case .denied:
            var denied = DroppedRecordsByCategory()
            released.forEach { denied.add($0) }
            membership.report(denied.reports)
            forget(released)
        case .undecided:
            break
        }
    }

    /// Tells each store keeping one of `records` to forget it: they were dropped on purpose.
    fileprivate func forget(_ records: [EventRecord]) {
        // Grouped by store, so each store is told once (one transaction, for a database).
        var positions: [(acknowledger: any Acknowledger, positions: [UInt64])] = []
        for record in records {
            guard let tag = record.deliveryTag else { continue }
            if let index = positions.firstIndex(where: { $0.acknowledger === tag.acknowledger }) {
                positions[index].positions.append(tag.position)
            } else {
                positions.append((tag.acknowledger, [tag.position]))
            }
        }
        for store in positions {
            store.acknowledger.acknowledge(store.positions)
        }
    }
}

extension EventRecord {
    /// This record, revealing its event's sensitive values, as a tracker delivers its own.
    fileprivate var revealingSensitiveValues: EventRecord {
        var record = self
        record.revealsSensitiveValues = true
        return record
    }
}
