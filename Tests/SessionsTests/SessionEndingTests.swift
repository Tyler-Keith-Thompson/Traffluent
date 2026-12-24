import Events
import Foundation
import Instrumentation
import Sessions
import Synchronization
import Testing
import Trackers

@Suite("Sessions: ending one on demand", .timeLimit(.minutes(1)))
struct SessionEndingTests {
    struct Tapped: Event {
        var number: Int
    }

    enum ScreenKey: ServiceContextKey {
        typealias Value = String
    }

    @Test("Ending the session puts the next event in a new one, though it comes within the timeout, and leaves the queued ones in theirs")
    func endsInTrackingOrder() async throws {
        let time = Date(timeIntervalSinceReferenceDate: 1_000)
        let sut = Tracker(enrichers: [.sessions()], now: { time })
        let expected = [
            "SessionStarted()", "Tapped(number: 1)", "Tapped(number: 2)", "SessionEnded(duration: 0.0 seconds)",
            "SessionStarted()", "Tapped(number: 3)",
        ]

        // Nothing waits for the worker, so it may reach the first events after the end is called.
        sut.track(Tapped(number: 1))
        sut.track(Tapped(number: 2))
        sut.endSession()
        sut.track(Tapped(number: 3))
        await sut.finish()

        var records: [EventRecord] = []
        for await record in sut.records {
            records.append(record)
        }
        let actual = records.map { String(describing: $0.event) }
        try #require(actual == expected)
        let sessions = try records.map { try #require($0.context[SessionKey.self]) }
        #expect(Set(sessions[0 ... 3]).count == 1)
        #expect(Set(sessions[4 ... 5]).count == 1)
        #expect(sessions[3] != sessions[4])
    }

    @Test("Events the worker hasn't reached when the session is ended keep the session they were tracked in")
    func unreachedEventsKeepTheirSession() async throws {
        let (gate, opening) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        // Holds the worker on the first event, so the end is called before it reaches the second.
        let holding = Enricher { context in
            guard context[ScreenKey.self] == "held" else { return }
            opening.finish()
            release.wait()
        }
        let sut = Tracker(enrichers: [holding, .sessions(kinds: [])])
        var held = ServiceContext.topLevel
        held[ScreenKey.self] = "held"

        ServiceContext.withValue(held) {
            sut.track(Tapped(number: 1))
        }
        for await _ in gate {}
        sut.track(Tapped(number: 2))
        sut.endSession()
        sut.track(Tapped(number: 3))
        release.signal()
        await sut.finish()

        var sessions: [UUID] = []
        for await record in sut.records {
            sessions.append(try #require(record.context[SessionKey.self]))
        }
        try #require(sessions.count == 3)
        #expect(sessions[0] == sessions[1])
        #expect(sessions[1] != sessions[2])
    }

    @Test("Ending a session follows the enricher's kinds, and starts a new one whatever they are", arguments: [
        ([], ["Tapped", "Tapped"]),
        ([.started], ["SessionStarted", "Tapped", "SessionStarted", "Tapped"]),
        ([.ended], ["Tapped", "SessionEnded", "Tapped"]),
        ([.started, .ended], ["SessionStarted", "Tapped", "SessionEnded", "SessionStarted", "Tapped"]),
    ] as [(Set<SessionEventKind>, [String])])
    func followsKinds(kinds: Set<SessionEventKind>, expected: [String]) async {
        let sut = Tracker(enrichers: [.sessions(kinds: kinds)])

        sut.track(Tapped(number: 1))
        sut.endSession()
        sut.track(Tapped(number: 2))
        await sut.finish()

        var actual: [String] = []
        var sessions: Set<UUID?> = []
        for await record in sut.records {
            actual.append(record.name)
            sessions.insert(record.context[SessionKey.self])
        }
        #expect(actual == expected)
        #expect(sessions.count == 2)
    }

    @Test("Ending a session before any event, or again with no event between, makes no empty session")
    func noEmptySessions() async {
        let sut = Tracker(enrichers: [.sessions()])
        let expected = ["SessionStarted", "Tapped", "SessionEnded", "SessionStarted", "Tapped"]

        sut.endSession()
        sut.track(Tapped(number: 1))
        sut.endSession()
        sut.endSession()
        sut.track(Tapped(number: 2))
        await sut.finish()

        var actual: [String] = []
        for await record in sut.records {
            actual.append(record.name)
        }
        #expect(actual == expected)
    }

    @Test("A reader of the tracker's sessions gets each session once when the app ends one")
    func readersGetEachSessionOnce() async throws {
        let sut = Tracker(enrichers: [.sessions()])
        let stream = sut.sessions()

        sut.track(Tapped(number: 1))
        sut.endSession()
        sut.track(Tapped(number: 2))
        sut.track(Tapped(number: 3))
        await sut.finish()

        var expected: [UUID] = []
        for await record in sut.records where record.event is SessionStarted {
            expected.append(try #require(record.context[SessionKey.self]))
        }
        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual.count == 2)
        #expect(actual == expected)
    }

    @Test("The end is stamped with the time of the session's last event, lasts from its first to its last, and holds the context endSession was called in")
    func endRecord() async throws {
        let origin = Date(timeIntervalSinceReferenceDate: 1_000)
        let time = Mutex(origin)
        let sut = Tracker(enrichers: [.sessions()], now: { time.withLock { $0 } })
        var settings = ServiceContext.topLevel
        settings[ScreenKey.self] = "Settings"
        let expectedEvent = SessionEnded(duration: .seconds(90))

        sut.track(Tapped(number: 1))
        time.withLock { $0 = origin.addingTimeInterval(90) }
        sut.track(Tapped(number: 2))
        time.withLock { $0 = origin.addingTimeInterval(120) }
        ServiceContext.withValue(settings) {
            sut.endSession()
        }
        sut.track(Tapped(number: 3))
        await sut.finish()

        var ends: [EventRecord] = []
        for await record in sut.records where record.event is SessionEnded {
            ends.append(record)
        }
        try #require(ends.count == 1)
        #expect(ends[0].event as? SessionEnded == expectedEvent)
        #expect(ends[0].timestamp == origin.addingTimeInterval(90))
        #expect(ends[0].context[ScreenKey.self] == "Settings")
    }
}
