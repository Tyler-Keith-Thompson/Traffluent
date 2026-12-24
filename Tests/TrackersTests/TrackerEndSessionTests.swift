import Events
import Foundation
import Instrumentation
import Synchronization
import Testing
import Trackers

/// The tracker's half of ending a session: when it asks its enrichers to, and what it does with what
/// they return. The sessions enricher itself is in SessionsTests.
@Suite("Tracker: ending the session", .timeLimit(.minutes(1)))
struct TrackerEndSessionTests {
    struct Tapped: Event {
        var number: Int
    }

    struct Ended: Event {}

    enum TrailKey: ServiceContextKey {
        typealias Value = String
    }

    /// Numbers its sessions from 1, each started by the first record after the one before ended.
    final class NumberedSessions: Sendable {
        private let state = Mutex((count: 0, isOpen: false))

        static func id(_ number: Int) -> UUID {
            UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(number)))
        }

        var enricher: Enricher {
            Enricher(
                records: { record in
                    let number = self.state.withLock { state in
                        if !state.isOpen {
                            state = (state.count + 1, true)
                        }
                        return state.count
                    }
                    record.context[SessionKey.self] = Self.id(number)
                    record.context[TrailKey.self] = (record.context[TrailKey.self] ?? "") + "s"
                    return []
                },
                endingSession: { context in
                    let number: Int? = self.state.withLock { state in
                        defer { state.isOpen = false }
                        return state.isOpen ? state.count : nil
                    }
                    guard let number else { return nil }
                    return EndedSession(id: Self.id(number), record: EventRecord(event: Ended(), timestamp: .distantPast, sourceLocation: nil, context: context))
                }
            )
        }
    }

    @Test("The end is delivered in its order with the tracked events, its context the caller's as every other enricher leaves it, with the ended session's key")
    func endPassesTheEnrichers() async throws {
        let before = Enricher { context in
            context[TrailKey.self] = (context[TrailKey.self] ?? "") + "a"
            context[SessionKey.self] = nil
        }
        let after = Enricher { $0[TrailKey.self] = ($0[TrailKey.self] ?? "") + "b" }
        let sut = Tracker(enrichers: [before, NumberedSessions().enricher, after])
        let copy = sut.enriched(by: Enricher { $0[TrailKey.self] = ($0[TrailKey.self] ?? "") + "c" })
        var context = ServiceContext.topLevel
        context[TrailKey.self] = "-"
        let expectedNames = ["Tapped", "Ended", "Tapped"]
        let expectedTrails = ["asb", "-cab", "asb"]
        let expectedSessions = [1, 1, 2].map(NumberedSessions.id)

        sut.track(Tapped(number: 1))
        ServiceContext.withValue(context) {
            copy.endSession()
        }
        sut.track(Tapped(number: 2))
        await sut.finish()

        var records: [EventRecord] = []
        for await record in sut.records {
            records.append(record)
        }
        #expect(records.map(\.name) == expectedNames)
        #expect(records.map { $0.context[TrailKey.self] } == expectedTrails)
        #expect(records.map { $0.context[SessionKey.self] } == expectedSessions)
    }

    @Test("Of two enrichers that keep sessions, each one's end is delivered, and neither is run on the other's")
    func twoSessionEnrichers() async {
        let sut = Tracker(enrichers: [NumberedSessions().enricher, NumberedSessions().enricher])
        let expectedTrails: [String?] = ["ss", nil, nil]

        sut.track(Tapped(number: 1))
        sut.endSession()
        await sut.finish()

        var actualTrails: [String?] = []
        for await record in sut.records {
            actualTrails.append(record.context[TrailKey.self])
        }
        #expect(actualTrails == expectedTrails)
    }

    @Test("A copy's end starts no session in the tracker's own enricher, which has none open")
    func endStartsNoOtherSession() async {
        let sut = Tracker(enrichers: [NumberedSessions().enricher])
        let copy = sut.enriched(by: NumberedSessions().enricher)
        let expected = ["Tapped", "Ended", "Ended"]

        copy.track(Tapped(number: 1))
        sut.endSession()
        copy.endSession()
        await sut.finish()

        var actual: [String] = []
        for await record in sut.records {
            actual.append(record.name)
        }
        #expect(actual == expected)
    }

    @Test("The end's record reveals sensitive values, as every record a tracker delivers does")
    func endRevealsSensitiveValues() async throws {
        let sut = Tracker(enrichers: [NumberedSessions().enricher])
        let expected = "account-42"

        sut.track(Tapped(number: 1))
        sut.endSession()
        await sut.finish()

        var last: EventRecord?
        for await record in sut.records {
            last = record
        }
        let end = try #require(last)
        #expect(end.event is Ended)
        #expect(end.reveal(Sensitive(expected)) == expected)
    }

    @Test("Ending a copy's session ends the one an enricher of the copy keeps")
    func copysOwnSessions() async {
        let sut = Tracker()
        let copy = sut.enriched(by: NumberedSessions().enricher)
        let expected = [1, 1, 2].map(NumberedSessions.id)

        copy.track(Tapped(number: 1))
        sut.endSession()  // the tracker has no session to end
        copy.endSession()
        copy.track(Tapped(number: 2))
        await sut.finish()

        var actual: [UUID?] = []
        for await record in sut.records {
            actual.append(record.context[SessionKey.self])
        }
        #expect(actual == expected)
    }

    @Test("A sampler samples the end as any record, and a denied category's end isn't delivered")
    func sampledAndGated() async throws {
        let sampled = Tracker(enrichers: [NumberedSessions().enricher], samplers: [.events(of: Ended.self, rate: try SampleRate(0))])
        let consent = Consent([.analytics: .granted])
        let gated = Tracker(consent: consent, enrichers: [NumberedSessions().enricher])
        let expected = ["Tapped"]

        sampled.track(Tapped(number: 1))
        sampled.endSession()
        await sampled.finish()
        gated.track(Tapped(number: 1))
        await gated.flush()
        consent.deny(.analytics)
        gated.endSession()
        await gated.finish()

        var actualSampled: [String] = []
        for await record in sampled.records {
            actualSampled.append(record.name)
        }
        var actualGated: [String] = []
        for await record in gated.records {
            actualGated.append(record.name)
        }
        #expect(actualSampled == expected)
        #expect(actualGated == expected)
    }

    @Test("A reader starting after the session ended isn't given it, only the next one")
    func endedSessionIsNotCurrent() async {
        let sut = Tracker(enrichers: [NumberedSessions().enricher])
        let expected = [NumberedSessions.id(2)]

        sut.track(Tapped(number: 1))
        sut.endSession()
        await sut.flush()
        let stream = sut.sessions()
        sut.track(Tapped(number: 2))
        await sut.finish()

        var actual: [UUID] = []
        for await session in stream {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("Ending the session of one copy leaves another session reached since the current one")
    func otherSessionStaysCurrent() async {
        let sut = Tracker()
        let copy = sut.enriched(by: NumberedSessions().enricher)
        let other = NumberedSessions.id(9)
        var context = ServiceContext.topLevel
        context[SessionKey.self] = other
        let expected = [other]

        copy.track(Tapped(number: 1))
        ServiceContext.withValue(context) {
            sut.track(Tapped(number: 2))
        }
        copy.endSession()
        await sut.finish()

        var actual: [UUID] = []
        for await session in sut.sessions() {
            actual.append(session)
        }
        #expect(actual == expected)
    }

    @Test("Ending the session changes nothing without an enricher that keeps sessions, once finished, or on a no-op tracker")
    func nothingToEnd() async {
        let sut = Tracker()
        let expected = ["Tapped"]

        sut.track(Tapped(number: 1))
        sut.endSession()
        await sut.finish()
        sut.endSession()
        Tracker.noOp.endSession()

        var actual: [String] = []
        for await record in sut.records {
            actual.append(record.name)
        }
        #expect(actual == expected)
    }
}
