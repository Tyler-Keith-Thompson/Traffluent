import Events
import Foundation
import Instrumentation
import Persistence
import Synchronization
import Testing
import Trackers

@Suite("Tracker: following sessions", .timeLimit(.minutes(1)))
struct TrackerSessionsTests {
    struct Tapped: Event {
        var number: Int
    }

    /// A store holding nothing but `recovered`, the records an earlier run kept.
    final class RecoveringStore: RecordStore {
        let recovered: Mutex<[EventRecord]>

        init(recovered: [EventRecord]) {
            self.recovered = Mutex(recovered)
        }

        func append(_ record: EventRecord) -> EventRecord {
            record
        }

        func takeRecoveredRecords() -> [EventRecord] {
            recovered.withLock { recovered in
                defer { recovered = [] }
                return recovered
            }
        }

        func synchronize() {}
    }

    @Test("A reader learns each session once, as the worker reaches its first record, in order")
    func eachSessionOnce() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let sessions: [UUID?] = [first, first, second, second, first]
        let sut = Tracker()
        let stream = sut.sessions()
        let expected = [first, second, first]

        for (number, session) in sessions.enumerated() {
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session
            ServiceContext.withValue(context) {
                sut.track(Tapped(number: number))
            }
        }
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("A record without a session neither starts one nor ends the one before it")
    func recordWithoutSession() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let sessions: [UUID?] = [nil, first, nil, first]
        let sut = Tracker()
        let stream = sut.sessions()
        let expected = [first]

        for (number, session) in sessions.enumerated() {
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session
            ServiceContext.withValue(context) {
                sut.track(Tapped(number: number))
            }
        }
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("The session an enricher sets counts, whichever stage sets it")
    func sessionFromEnricher() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let tracker = Tracker(enrichers: [Enricher(records: { record in
            if let tapped = record.event as? Tapped, tapped.number >= 2 {
                record.context[SessionKey.self] = second
            }
            return []
        })])
        let sut = tracker.enriched(by: Enricher { $0[SessionKey.self] = first })
        let stream = sut.sessions()
        let expected = [first, second]

        sut.track(Tapped(number: 1))
        sut.track(Tapped(number: 2))
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("A session whose every record the samplers drop still counts: its records joined it")
    func sampledOutSessionCounts() async throws {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let sessions: [UUID?] = [first, second]
        let sut = Tracker(samplers: [.events(where: { _ in true }, rate: try SampleRate(0))])
        let stream = sut.sessions()
        let expected = [first, second]

        for (number, session) in sessions.enumerated() {
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session
            ServiceContext.withValue(context) {
                sut.track(Tapped(number: number))
            }
        }
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("A session the copy's deduplication drops every record of still counts")
    func deduplicatedSessionCounts() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let tracker = Tracker()
        // Every record's identity is one, and the key's value never changes, so all but the
        // first record are dropped.
        let sut = tracker.deduplicated(within: GroupKey.self) { _ in 0 }
        let sessions: [UUID?] = [first, second]
        let stream = sut.sessions()
        let expected = [first, second]

        for (number, session) in sessions.enumerated() {
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session
            context[GroupKey.self] = "one"
            ServiceContext.withValue(context) {
                sut.track(Tapped(number: number))
            }
        }
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    enum GroupKey: ServiceContextKey {
        typealias Value = String
    }

    @Test("Records a store recovered from an earlier run carry earlier sessions, which don't count")
    func recoveredRecordsDontCount() async {
        let earlier = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let current = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        var recoveredContext = ServiceContext.topLevel
        recoveredContext[SessionKey.self] = earlier
        let store = RecoveringStore(recovered: [
            EventRecord(event: Tapped(number: 0), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil, context: recoveredContext),
        ])
        let sut = Tracker(store: store)
        let stream = sut.sessions()
        let expected = [current]

        var context = ServiceContext.topLevel
        context[SessionKey.self] = current
        ServiceContext.withValue(context) {
            sut.track(Tapped(number: 1))
        }
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("A reader started during a session starts with that session")
    func laterReaderStartsWithCurrent() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let sut = Tracker()
        var firstContext = ServiceContext.topLevel
        firstContext[SessionKey.self] = first
        ServiceContext.withValue(firstContext) {
            sut.track(Tapped(number: 1))
        }
        await sut.flush()
        let stream = sut.sessions()
        let expected = [first, second]

        var secondContext = ServiceContext.topLevel
        secondContext[SessionKey.self] = second
        ServiceContext.withValue(secondContext) {
            sut.track(Tapped(number: 2))
        }
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("Two readers follow the sessions at once: one reads them all while the other holds its stream unread")
    func independentReaders() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let sessions: [UUID?] = [first, second]
        let sut = Tracker()
        let held = sut.sessions()
        let reading = sut.sessions()
        var heldIterator = held.makeAsyncIterator()
        let expected = [first, second]

        for (number, session) in sessions.enumerated() {
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session
            ServiceContext.withValue(context) {
                sut.track(Tapped(number: number))
            }
        }
        await sut.finish()

        var actualReading: [UUID] = []
        for await session in reading {
            actualReading.append(session)
        }
        var actualHeld: [UUID] = []
        while let session = await heldIterator.next() {
            actualHeld.append(session)
        }
        #expect(actualReading == expected)
        #expect(actualHeld == expected)
    }

    @Test("A reader's stream ends once the tracker finishes, though no session came")
    func endsOnFinish() async {
        let sut = Tracker()
        let stream = sut.sessions()
        let expected: [UUID] = []

        sut.track(Tapped(number: 1))
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("A stream made after the tracker finished yields its last session, then ends")
    func streamAfterFinish() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let second = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 2))
        let sessions: [UUID?] = [first, second]
        let sut = Tracker()
        for (number, session) in sessions.enumerated() {
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session
            ServiceContext.withValue(context) {
                sut.track(Tapped(number: number))
            }
        }
        await sut.finish()
        let expected = [second]

        var actual: [UUID] = []
        for await session in sut.sessions() {
            actual.append(session)
        }

        #expect(actual == expected)
        #expect(sut.sessionStreamCount == 0)
    }

    @Test("A reader's stream ends once every copy of the tracker is released")
    func endsWhenReleased() async {
        let first = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        func sessions() -> AsyncStream<UUID> {
            let tracker = Tracker()
            let sessions = tracker.sessions()
            var context = ServiceContext.topLevel
            context[SessionKey.self] = first
            ServiceContext.withValue(context) {
                tracker.track(Tapped(number: 1))
            }
            return sessions
        }
        let sut = sessions()
        let expected = [first]

        var actual: [UUID] = []
        for await session in sut {
            actual.append(session)
        }

        #expect(actual == expected)
    }

    @Test("A cancelled reader's stream is let go by the tracker")
    func cancelledReaderForgotten() async {
        let sut = Tracker()
        let stream = sut.sessions()
        let openBefore = sut.sessionStreamCount
        let reader = Task {
            for await _ in stream {}
        }

        reader.cancel()
        await reader.value
        let actual = sut.sessionStreamCount
        await sut.finish()

        #expect(openBefore == 1)
        #expect(actual == 0)
    }

    @Test("A stream its reader lets go of is let go by the tracker")
    func releasedStreamForgotten() async {
        let sut = Tracker()
        let kept = sut.sessions()

        do {
            _ = sut.sessions()
        }
        let actual = sut.sessionStreamCount
        await sut.finish()
        for await _ in kept {}

        #expect(actual == 1)
    }

    @Test("Every stream is let go once the tracker finishes")
    func finishedStreamsForgotten() async {
        let sut = Tracker()
        let stream = sut.sessions()

        await sut.finish()
        let actual = sut.sessionStreamCount
        for await _ in stream {}

        #expect(actual == 0)
    }

    @Test("A never-set view tracker with nothing bootstrapped gives a stream that ends at once, empty")
    func viewDefaultStreamEnds() async {
        let sut = Tracker.viewDefault(environment: [:])
        let expected: [UUID] = []

        var actual: [UUID] = []
        for await session in sut.sessions() {
            actual.append(session)
        }

        #expect(actual == expected)
        #expect(sut.sessionStreamCount == 0)
    }

    @Test("A no-op tracker's stream ends at once, empty, and counts no stream")
    func noOpStreamEnds() async {
        let sut = Tracker.noOp.enriched(by: Enricher { _ in })
        let expected: [UUID] = []

        var actual: [UUID] = []
        for await session in sut.sessions() {
            actual.append(session)
        }

        #expect(actual == expected)
        #expect(sut.sessionStreamCount == 0)
    }
}
