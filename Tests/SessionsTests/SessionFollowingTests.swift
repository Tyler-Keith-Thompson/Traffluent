import Events
import Foundation
import Instrumentation
import Sessions
import Synchronization
import Testing
import Trackers

@Suite("Sessions: following them, and deduplicating within one", .timeLimit(.minutes(1)))
struct SessionFollowingTests {
    struct Exposed: Event {
        var flag: String
        var number: Int
    }

    @Test("Code holding only the tracker learns each new session's key from sessions(), without an enricher of its own")
    func followsSessions() async throws {
        let origin = Date(timeIntervalSinceReferenceDate: 1_000)
        let timeout = Duration.seconds(60)
        let now = Mutex(origin)
        let tracker = Tracker(enrichers: [try .sessions(timeout: timeout)], now: { now.withLock { $0 } })
        let sut = tracker.sessions()

        tracker.track(Exposed(flag: "a", number: 1))
        now.withLock { $0 = origin.addingTimeInterval(10) }
        tracker.track(Exposed(flag: "a", number: 2))
        now.withLock { $0 = origin.addingTimeInterval(100) }
        tracker.track(Exposed(flag: "a", number: 3))
        await tracker.finish()

        var expected: [UUID] = []
        for await record in tracker.records {
            if let session = record.context[SessionKey.self], expected.last != session {
                expected.append(session)
            }
        }
        var actual: [UUID] = []
        for await session in sut {
            actual.append(session)
        }
        #expect(expected.count == 2)
        #expect(actual == expected)
    }

    @Test("A copy deduplicated within the session keeps an event once a session, judged by the session the event joins: a timeout starts a new one, with SessionStarted before it")
    func oncePerSession() async throws {
        let origin = Date(timeIntervalSinceReferenceDate: 1_000)
        let timeout = Duration.seconds(60)
        let now = Mutex(origin)
        let tracker = Tracker(enrichers: [try .sessions(timeout: timeout)], now: { now.withLock { $0 } })
        let sut = tracker.deduplicated(within: SessionKey.self) { ($0.event as? Exposed)?.flag }
        let expected = [
            "SessionStarted()",
            "Exposed(flag: \"a\", number: 1)",
            "SessionEnded(duration: 10.0 seconds)",
            "SessionStarted()",
            "Exposed(flag: \"a\", number: 3)",
        ]

        sut.track(Exposed(flag: "a", number: 1))
        now.withLock { $0 = origin.addingTimeInterval(10) }
        sut.track(Exposed(flag: "a", number: 2))
        now.withLock { $0 = origin.addingTimeInterval(70) }
        sut.track(Exposed(flag: "a", number: 3))
        sut.track(Exposed(flag: "a", number: 4))
        await tracker.finish()

        var records: [EventRecord] = []
        for await record in tracker.records {
            records.append(record)
        }
        let actual = records.map { String(describing: $0.event) }
        #expect(actual == expected)
        let first = try #require(records[1].context[SessionKey.self])
        let second = try #require(records[4].context[SessionKey.self])
        #expect(first != second)
        #expect(records[3].context[SessionKey.self] == second)
    }
}
