// The examples of the "Sessions and Standard Context" article
// (Sources/Traffluent/Traffluent.docc/SessionsAndStandardContext.md), verbatim, so the article
// cannot drift from the code.

import Foundation
import Instrumentation
import Synchronization
import Testing
import Traffluent

// Private: its events share their names with other events of this test target, and @Event
// leaves a private type's events out of the link check of names (DefiningEvents, Limits).
@Suite("Sessions and standard context examples", .timeLimit(.minutes(1)))
private struct SessionsAndStandardContextExamplesTests {
    @Event
    struct SignedUp {
        var plan: String
    }

    @Test("Sessions")
    func sessions() async throws {
        let tracker = Tracker(enrichers: [.sessions()])
        tracker.track(SignedUp(plan: "pro"))  // its record's context[SessionKey.self] is the session's UUID
        await tracker.finish()

        var records = tracker.records.makeAsyncIterator()
        let started = try #require(await records.next())
        let signedUp = try #require(await records.next())
        #expect(started.event is SessionStarted)
        #expect(signedUp.context[SessionKey.self] != nil)
        #expect(signedUp.context[SessionKey.self] == started.context[SessionKey.self])
    }

    enum AnonymousIDKey: ServiceContextKey {
        typealias Value = UUID
    }

    /// The app's own anonymous identifier, which the user can reset.
    final class AnonymousID: Sendable {
        private let identifier = Mutex(UUID())

        var current: UUID {
            identifier.withLock { $0 }
        }

        func reset() {
            identifier.withLock { $0 = UUID() }
        }
    }

    @Test("Starting a new session yourself")
    func startingANewSession() async throws {
        let anonymousID = AnonymousID()
        let identifier = Enricher { $0[AnonymousIDKey.self] = anonymousID.current }
        let tracker = Tracker(enrichers: [.sessions(), identifier])
        let expectedNames = ["SessionStarted", "SignedUp", "SessionEnded", "SessionStarted", "SignedUp"]

        tracker.track(SignedUp(plan: "pro"))  // in the current session

        tracker.endSession()  // tracks SessionEnded, still beside the old identifier
        await tracker.flush()  // the enricher has read the old identifier for every event so far
        anonymousID.reset()
        tracker.track(SignedUp(plan: "free"))  // starts a new session, beside the new identifier
        await tracker.finish()

        var records: [EventRecord] = []
        for await record in tracker.records {
            records.append(record)
        }
        let sessions = records.map { $0.context[SessionKey.self] }
        let identifiers = records.map { $0.context[AnonymousIDKey.self] }
        #expect(records.map(\.name) == expectedNames)
        #expect(Set(sessions.prefix(3)).count == 1)
        #expect(Set(sessions.suffix(2)).count == 1)
        #expect(sessions.first != sessions.last)
        #expect(Set(identifiers.prefix(3)).count == 1)
        #expect(Set(identifiers.suffix(2)).count == 1)
        #expect(identifiers.first != identifiers.last)
    }

    @Test("Starting a new session as the user opts back in")
    func newSessionOnOptingIn() async throws {
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent, enrichers: [.sessions()])
        let expectedNames = ["SessionStarted", "SignedUp", "SessionStarted", "SignedUp"]

        tracker.track(SignedUp(plan: "pro"))
        consent.deny(.analytics)
        tracker.track(SignedUp(plan: "denied"))
        tracker.endSession()
        consent.grant(.analytics)
        tracker.track(SignedUp(plan: "free"))
        await tracker.finish()

        var records: [EventRecord] = []
        for await record in tracker.records {
            records.append(record)
        }
        let sessions = records.map { $0.context[SessionKey.self] }
        #expect(records.map(\.name) == expectedNames)
        #expect(sessions.first != sessions.last)
    }

    @Event
    struct FlagExposed {
        var flag: String
        var variant: String
    }

    /// The flag integration's per-session state: here, the sessions it was told of.
    actor Flags {
        var sessions: [UUID] = []

        func startSession(_ session: UUID) {
            sessions.append(session)
        }
    }

    @Test("Acting once per session")
    func actingOncePerSession() async throws {
        let flags = Flags()
        let expectedNames = ["SessionStarted", "FlagExposed"]

        let tracker = Tracker(enrichers: [.sessions()])

        let exposures = tracker.deduplicated(within: SessionKey.self) { record in
            (record.event as? FlagExposed)?.flag
        }
        exposures.track(FlagExposed(flag: "new-checkout", variant: "b"))
        exposures.track(FlagExposed(flag: "new-checkout", variant: "b"))  // dropped: already tracked this session

        let sessions = tracker.sessions()
        let following = Task {
            for await session in sessions {
                await flags.startSession(session)
            }
        }

        await tracker.finish()
        await following.value
        var records: [EventRecord] = []
        for await record in tracker.records {
            records.append(record)
        }
        let session = try #require(records.first?.context[SessionKey.self])
        #expect(records.map(\.name) == expectedNames)
        #expect(await flags.sessions == [session])
    }

    @Test("Standard context")
    func standardContext() async throws {
        let tracker = Tracker(enrichers: [.application(), .device(), .operatingSystem(), .locale(), .network()])
        tracker.track(SignedUp(plan: "pro"))  // its record's context[OperatingSystemKey.self]?.name is "iOS" on an iPhone
        await tracker.finish()

        var records = tracker.records.makeAsyncIterator()
        let record = try #require(await records.next())
        #expect(record.context[ApplicationKey.self] == ApplicationKey.Value.current)
        #expect(record.context[OperatingSystemKey.self] == OperatingSystemKey.Value.current)
        #expect(record.context[DeviceKey.self] == DeviceKey.Value.current)
        #expect(record.context[LocaleKey.self]?.identifier == Locale.current.identifier)
    }

    @Test("Standard context on a server")
    func standardContextOnAServer() async throws {
        let tracker = Tracker(enrichers: [
            .application(ApplicationKey.Value(bundleIdentifier: "com.example.server", version: "1.2.0", build: "42")),
            .operatingSystem(),
        ])
        tracker.track(SignedUp(plan: "pro"))
        await tracker.finish()

        var records = tracker.records.makeAsyncIterator()
        let record = try #require(await records.next())
        #expect(record.context[ApplicationKey.self]?.version == "1.2.0")
        #expect(record.context[DeviceKey.self] == nil)
    }
}
