// The identity closure blocks a thread here on purpose: the worker calls it synchronously.
import Dispatch
import Events
import Foundation
import Instrumentation
import Synchronization
import Testing
import Trackers

@Suite("Tracker: a deduplicated copy", .timeLimit(.minutes(1)))
struct DeduplicationTests {
    struct Exposed: Event {
        var flag: String
        var number: Int
    }

    struct Marker: Event {
        var number: Int
    }

    enum GroupKey: ServiceContextKey {
        typealias Value = String
    }

    /// A gate the worker waits at until the test opens it, and stays open from then on.
    final class Gate: Sendable {
        private let opened = Mutex(false)
        private let semaphore = DispatchSemaphore(value: 0)
        let entered: AsyncStream<Void>
        private let entering: AsyncStream<Void>.Continuation

        init() {
            (entered, entering) = AsyncStream.makeStream(of: Void.self)
        }

        /// Announces the wait on ``entered``, then blocks until ``open()``.
        func wait() {
            entering.yield()
            guard !opened.withLock({ $0 }) else { return }
            semaphore.wait()
            // Passed on, so a later wait finds the gate open too.
            semaphore.signal()
        }

        func open() {
            opened.withLock { $0 = true }
            semaphore.signal()
        }
    }

    @Test("Within one value of the key, only each identity's first event is kept")
    func firstOfEachIdentity() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let flags = ["a", "a", "b", "a", "b", "c"]
        let expected = [0, 2, 5]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            for (number, flag) in flags.enumerated() {
                sut.track(Exposed(flag: flag, number: number))
            }
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("A new value of the key starts afresh, and only the latest value's identities are remembered")
    func newGroupStartsAfresh() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let groups = ["one", "one", "two", "two", "one"]
        let expected = [0, 2, 4]

        for (number, group) in groups.enumerated() {
            var context = ServiceContext.topLevel
            context[GroupKey.self] = group
            ServiceContext.withValue(context) {
                sut.track(Exposed(flag: "a", number: number))
            }
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("An event whose context has no value of the key is kept, and leaves the latest value's memory as it was")
    func noValueKept() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let groups: [String?] = [nil, nil, "one", nil, "one"]
        let expected = [0, 1, 2, 3]

        for (number, group) in groups.enumerated() {
            var context = ServiceContext.topLevel
            context[GroupKey.self] = group
            ServiceContext.withValue(context) {
                sut.track(Exposed(flag: "a", number: number))
            }
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("An event whose identity is nil is kept every time, so events of other types tracked through the copy are kept")
    func nilIdentityKept() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = ["Marker(number: 0)", "Exposed(flag: \"a\", number: 1)", "Marker(number: 2)", "Marker(number: 3)"]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Marker(number: 0))
            sut.track(Exposed(flag: "a", number: 1))
            sut.track(Marker(number: 2))
            sut.track(Exposed(flag: "a", number: 4))
            sut.track(Marker(number: 3))
        }
        await tracker.finish()

        var actual: [String] = []
        for await record in tracker.records {
            actual.append(String(describing: record.event))
        }
        #expect(actual == expected)
    }

    @Test("An event whose identity is nil is not remembered: the next event with an identity is judged as if it never came")
    func nilIdentityNotRemembered() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { record -> String? in
            guard let exposed = record.event as? Exposed, exposed.number != 0 else { return nil }
            return exposed.flag
        }
        let expected = [0, 1]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 0))
            sut.track(Exposed(flag: "a", number: 1))
            sut.track(Exposed(flag: "a", number: 2))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("An event whose identity is nil leaves the latest value's memory as it was, even in another value of the key")
    func nilIdentityKeepsGroup() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { record -> String? in
            guard let exposed = record.event as? Exposed, exposed.number != 1 else { return nil }
            return exposed.flag
        }
        let groups = ["one", "two", "one"]
        let expected = [0, 1]

        for (number, group) in groups.enumerated() {
            var context = ServiceContext.topLevel
            context[GroupKey.self] = group
            ServiceContext.withValue(context) {
                sut.track(Exposed(flag: "a", number: number))
            }
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("An event tracked while its category is denied is not remembered, so the same event tracked after a grant is kept")
    func deniedNotRemembered() async {
        let consent = Consent([.analytics: .denied])
        let tracker = Tracker(consent: consent)
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [1]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 0))
        }
        consent.grant(.analytics)
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 1))
            sut.track(Exposed(flag: "a", number: 2))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("An event held while its category is undecided is remembered, so its duplicate is dropped once it is granted")
    func heldRemembered() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [0, 3]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 0))
            sut.track(Exposed(flag: "a", number: 1))
        }
        consent.grant(.analytics)
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 2))
            sut.track(Exposed(flag: "b", number: 3))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("An event held while undecided stays remembered when a denial drops it")
    func heldThenDeniedRemembered() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [2]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 0))
        }
        consent.deny(.analytics)
        consent.grant(.analytics)
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 1))
            sut.track(Exposed(flag: "b", number: 2))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("The value the tracker's own enrichers set decides, as they run before the deduplication")
    func afterTrackerEnrichers() async {
        let tracker = Tracker(enrichers: [Enricher(records: { record in
            record.context[GroupKey.self] = (record.event as? Exposed).map { $0.number < 2 ? "one" : "two" }
            return []
        })])
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [0, 2]

        for number in 0 ..< 4 {
            sut.track(Exposed(flag: "a", number: number))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("The value a copy's enricher sets decides too, even when the deduplicated copy was made first")
    func afterCopyEnrichers() async {
        let tracker = Tracker()
        let sut = tracker
            .deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
            .enriched(by: Enricher { $0[GroupKey.self] = "one" })
        let expected = [0]

        sut.track(Exposed(flag: "a", number: 0))
        sut.track(Exposed(flag: "a", number: 1))
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("A deduplicated copy keeps the tracker's clock and the enrichers of the copy it was made from")
    func keepsClockAndEnrichers() async {
        let expectedTimestamp = Date(timeIntervalSince1970: 1_000)
        let tracker = Tracker(now: { expectedTimestamp })
        let sut = tracker
            .enriched(by: Enricher { $0[GroupKey.self] = "one" })
            .deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [0]

        sut.track(Exposed(flag: "a", number: 0))
        sut.track(Exposed(flag: "a", number: 1))
        await tracker.finish()

        var actual: [Int] = []
        var actualTimestamps: [Date] = []
        var actualGroups: [String?] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
            actualTimestamps.append(record.timestamp)
            actualGroups.append(record.context[GroupKey.self])
        }
        #expect(actual == expected)
        #expect(actualTimestamps == [expectedTimestamp])
        #expect(actualGroups == ["one"])
    }

    @Test("Records an enricher adds beside a tracked event are kept, and only the tracked event is judged")
    func addedRecordsKept() async {
        let tracker = Tracker(enrichers: [Enricher(records: { record in
            guard let exposed = record.event as? Exposed else { return [] }
            return [EventRecord(event: Marker(number: exposed.number), timestamp: record.timestamp, sourceLocation: nil, context: record.context)]
        })])
        // Each marker's identity is new, so a rule that judged a marker would keep every event.
        let sut = tracker.deduplicated(within: GroupKey.self) { record in
            (record.event as? Exposed)?.flag ?? "marker \((record.event as? Marker)?.number ?? -1)"
        }
        let expected = ["Marker(number: 0)", "Exposed(flag: \"a\", number: 0)", "Marker(number: 1)", "Marker(number: 2)"]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            for number in 0 ..< 3 {
                sut.track(Exposed(flag: "a", number: number))
            }
        }
        await tracker.finish()

        var actual: [String] = []
        for await record in tracker.records {
            actual.append(String(describing: record.event))
        }
        #expect(actual == expected)
    }

    @Test("Copies of the copy, enriched or deduplicated again, share its memory; another call has its own, and the tracker itself keeps everything")
    func copiesShareMemory() async {
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let enrichedCopy = sut.enriched(by: Enricher { _ in })
        let deduplicatedCopy = sut.deduplicated(within: GroupKey.self) { $0.event is Exposed }
        let other = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [0, 3, 4, 5]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 0))
            sut.track(Exposed(flag: "a", number: 1))
            enrichedCopy.track(Exposed(flag: "a", number: 2))
            other.track(Exposed(flag: "a", number: 3))
            tracker.track(Exposed(flag: "a", number: 4))
            tracker.track(Exposed(flag: "a", number: 5))
            deduplicatedCopy.track(Exposed(flag: "a", number: 6))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("Deduplicating a copy again keeps an event only if each rule keeps it, and a rule remembers only what the rules before it kept")
    func stackedRules() async {
        let tracker = Tracker()
        let sut = tracker
            .deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.number }
            .deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        // (b, 1) is dropped by the first rule, so the second never sees it, and (b, 3) is new to it.
        let events = [("a", 1), ("a", 2), ("b", 1), ("b", 3), ("c", 4)]
        let expected = [1, 3, 4]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            for (flag, number) in events {
                sut.track(Exposed(flag: flag, number: number))
            }
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("A duplicate is dropped before the samplers, unreported; a record the samplers drop still counts as seen")
    func beforeSamplers() async throws {
        let tracker = Tracker(samplers: [.events(where: { ($0.event as? Exposed)?.number == 0 }, rate: try SampleRate(0))])
        let sut = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let expected: [Int] = [2]
        let expectedDropped = 1

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 0))
            sut.track(Exposed(flag: "a", number: 1))
            sut.track(Exposed(flag: "b", number: 2))
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        var actualDropped = 0
        for await report in tracker.samplingDropReports {
            actualDropped += report.recordCount
        }
        #expect(actual == expected)
        #expect(actualDropped == expectedDropped)
    }

    @Test("track returns while the identity is blocked: the worker deduplicates, not the caller")
    func trackDoesNotWaitForIdentity() async {
        let gate = Gate()
        let tracker = Tracker()
        let sut = tracker.deduplicated(within: GroupKey.self) { record in
            gate.wait()
            return (record.event as? Exposed)?.flag
        }
        let expected = [1, 3]
        var entered = gate.entered.makeAsyncIterator()
        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 1))
        }
        _ = await entered.next()

        ServiceContext.withValue(context) {
            sut.track(Exposed(flag: "a", number: 2))
            sut.track(Exposed(flag: "b", number: 3))
        }
        gate.open()
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }

    @Test("A no-op tracker's deduplicated copy drops every event too")
    func noOpCopyDrops() async {
        let sut = Tracker.noOp.deduplicated(within: GroupKey.self) { _ in 0 }

        sut.track(Exposed(flag: "a", number: 1))
        var actual = 0
        for await _ in sut.records {
            actual += 1
        }

        #expect(sut.isNoOp)
        #expect(actual == 0)
    }

    @Test("withTracker given a never-set view tracker's deduplicated copy inside another binding deduplicates through the bound tracker, after the bound copy's rule")
    func viewDefaultCopyBound() async {
        let tracker = Tracker()
        let bound = tracker.deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.number }
        let sut = Tracker.viewDefault(environment: [:]).deduplicated(within: GroupKey.self) { ($0.event as? Exposed)?.flag }
        let events = [("a", 1), ("a", 2), ("b", 1), ("b", 3)]
        let expected = [1, 3]

        var context = ServiceContext.topLevel
        context[GroupKey.self] = "one"
        ServiceContext.withValue(context) {
            withTracker(bound) {
                withTracker(sut) {
                    for (flag, number) in events {
                        Tracker.current.track(Exposed(flag: flag, number: number))
                    }
                }
            }
        }
        await tracker.finish()

        var actual: [Int] = []
        for await record in tracker.records {
            actual.append((record.event as? Exposed)?.number ?? -1)
        }
        #expect(actual == expected)
    }
}
