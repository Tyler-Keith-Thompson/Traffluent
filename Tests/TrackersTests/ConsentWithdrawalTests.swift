// A denial stops the records its consent had let through and no destination has been handed yet,
// wherever they wait: unread, in a batch, or in a busy destination's buffer.

import Afluent
import Destinations
import Events
import Foundation
import Synchronization
import Testing
import Trackers

@Suite("Consent: withdrawal", .timeLimit(.minutes(1)))
struct ConsentWithdrawalTests {
    struct Viewed: Event {
        var number: Int
    }

    struct AdClicked: Event {
        static let consentCategory = ConsentCategory.advertising
        var number: Int
    }

    /// Holds every batch until `gate` opens, after announcing the first on `entered`.
    final class Stuck: Destination {
        let entered = SingleValueSubject<Void>()
        let gate = SingleValueSubject<Void>()
        let received = Mutex<[[Int]]>([])

        func receive(_ batch: [EventRecord]) async {
            try? entered.send()
            try? await gate.execute()
            received.withLock { $0.append(batch.compactMap { ($0.event as? Viewed)?.number }) }
        }
    }

    /// The seconds after 1970 the tracker's clock gives the event being tracked.
    enum Clock {
        @TaskLocal static var seconds = 0.0
    }

    @Test("Records let through before a denial reach no destination, while a category still granted is delivered in order")
    func deniedBeforeDelivery() async throws {
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let sut = Tracker(consent: consent)
        let recorder = InMemoryDestination()
        let expected = [2, 4]

        sut.track(Viewed(number: 1))
        sut.track(AdClicked(number: 2))
        sut.track(Viewed(number: 3))
        sut.track(AdClicked(number: 4))
        await sut.flush()
        consent.deny(.analytics)
        await sut.finish()
        try await sut.records.batch(strategy: .count(10)).deliver(to: recorder).execute()

        #expect(recorder.records.count == expected.count)
        #expect(recorder.events(of: AdClicked.self).map(\.number) == expected)
    }

    @Test("A denial's records are reported once each, by category, however many destinations there are")
    func reportedOnce() async throws {
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let sut = Tracker(consent: consent, now: { Date(timeIntervalSince1970: Clock.seconds) })
        let reports = consent.dropReports
        let first = InMemoryDestination()
        let second = InMemoryDestination()
        let expected: [ConsentDropReport] = [
            .denied(category: .analytics, recordCount: 2, timestamps: Date(timeIntervalSince1970: 1) ... Date(timeIntervalSince1970: 3)),
            .denied(category: .advertising, recordCount: 1, timestamps: Date(timeIntervalSince1970: 2) ... Date(timeIntervalSince1970: 2)),
            // What the next denial drops, so a second report of the first's would come before it.
            .denied(category: .functional, recordCount: 1, timestamps: Date(timeIntervalSince1970: 4) ... Date(timeIntervalSince1970: 4)),
        ]
        Clock.$seconds.withValue(1) { sut.track(Viewed(number: 1)) }
        Clock.$seconds.withValue(2) { sut.track(AdClicked(number: 2)) }
        Clock.$seconds.withValue(3) { sut.track(Viewed(number: 3)) }
        await sut.flush()

        consent.deny(.analytics, .advertising)
        await sut.finish()
        try await sut.records.batch(strategy: .count(10)).deliver(to: first, second).execute()
        struct Opened: Event {
            static let consentCategory = ConsentCategory.functional
        }
        let next = Tracker(consent: consent, now: { Date(timeIntervalSince1970: 4) })
        next.track(Opened())
        consent.deny(.functional)
        await next.finish()

        var iterator = reports.makeAsyncIterator()
        var actual: [ConsentDropReport] = []
        while actual.count < expected.count, let report = await iterator.next() {
            actual.append(report)
        }
        #expect(actual == expected)
        #expect(first.records.isEmpty)
        #expect(second.records.isEmpty)
    }

    @Test("A grant after the denial delivers what is tracked after it, not what the denial stopped")
    func grantedAgain() async throws {
        let consent = Consent([.analytics: .granted])
        let sut = Tracker(consent: consent)
        let recorder = InMemoryDestination()
        let expected = [2]

        sut.track(Viewed(number: 1))
        consent.deny(.analytics)
        consent.grant(.analytics)
        sut.track(Viewed(number: 2))
        await sut.finish()
        try await sut.records.batch(strategy: .count(10)).deliver(to: recorder).execute()

        #expect(recorder.events(of: Viewed.self).map(\.number) == expected)
    }

    @Test("Records held, then granted, are stopped by a later denial, and held ones granted after an earlier denial are delivered")
    func heldThenGranted() async throws {
        let consent = Consent()
        let sut = Tracker(consent: consent)
        let recorder = InMemoryDestination()
        let expected = [2]
        consent.deny(.advertising)
        consent.grant(.advertising)

        sut.track(Viewed(number: 1))
        sut.track(AdClicked(number: 2))
        consent.grant(.analytics)
        consent.deny(.analytics)
        await sut.finish()
        try await sut.records.batch(strategy: .count(10)).deliver(to: recorder).execute()

        #expect(recorder.records.count == expected.count)
        #expect(recorder.events(of: AdClicked.self).map(\.number) == expected)
    }

    @Test("A denial doesn't recall the batch a destination is receiving, and stops the ones waiting in its buffer")
    func busyDestination() async throws {
        let consent = Consent([.analytics: .granted])
        let sut = Tracker(consent: consent)
        let destination = Stuck()
        let delivery = sut.records.batch(strategy: .count(1)).deliver(to: destination)
        let expected = [[1]]
        let running = Task { try await delivery.execute() }
        sut.track(Viewed(number: 1))
        try await destination.entered.execute()
        sut.track(Viewed(number: 2))
        await sut.flush()

        consent.deny(.analytics)
        try destination.gate.send()
        await sut.finish()
        try await running.value

        #expect(destination.received.withLock { $0 } == expected)
    }

    @Test("A denial after the tracker finished still stops its undelivered records")
    func deniedAfterFinish() async throws {
        let consent = Consent([.analytics: .granted])
        let sut = Tracker(consent: consent)
        let recorder = InMemoryDestination()
        sut.track(Viewed(number: 1))
        await sut.finish()

        consent.deny(.analytics)
        try await sut.records.batch(strategy: .count(10)).deliver(to: recorder).execute()

        #expect(recorder.records.isEmpty)
    }

    @Test("A denial's records whose times aren't all numbers are reported, spanning those that are", arguments: [
        ([Double.nan], 0.0 ... 0.0), ([Double.nan, 5], 5.0 ... 5.0), ([5, Double.nan, 3], 3.0 ... 5.0),
    ])
    func nanTimes(seconds: [Double], range: ClosedRange<Double>) async throws {
        let consent = Consent([.analytics: .granted])
        let sut = Tracker(consent: consent, now: { Date(timeIntervalSince1970: Clock.seconds) })
        let expected = ConsentDropReport.denied(
            category: .analytics, recordCount: seconds.count,
            timestamps: Date(timeIntervalSince1970: range.lowerBound) ... Date(timeIntervalSince1970: range.upperBound))
        for (number, second) in seconds.enumerated() {
            Clock.$seconds.withValue(second) { sut.track(Viewed(number: number)) }
        }
        await sut.flush()

        consent.deny(.analytics)
        await sut.finish()
        try await sut.records.batch(strategy: .count(10)).deliver(to: InMemoryDestination()).execute()

        var reports = consent.dropReports.makeAsyncIterator()
        #expect(await reports.next() == expected)
    }

    @Test("Each of two consents' records in one batch is judged by its own consent")
    func twoConsents() async throws {
        let denied = Consent([.analytics: .granted])
        let granted = Consent([.analytics: .granted])
        let first = Tracker(consent: denied)
        let second = Tracker(consent: granted)
        let recorder = InMemoryDestination()
        let expected = [2]
        first.track(Viewed(number: 1))
        second.track(Viewed(number: 2))
        await first.finish()
        await second.finish()
        var batch: [EventRecord] = []
        for await record in first.records { batch.append(record) }
        for await record in second.records { batch.append(record) }
        let (batches, input) = AsyncStream.makeStream(of: [EventRecord].self)
        input.yield(batch)
        input.finish()

        denied.deny(.analytics)
        try await batches.deliver(to: recorder).execute()

        #expect(recorder.events(of: Viewed.self).map(\.number) == expected)
    }

    @Test("A destination that keeps its records doesn't keep the consent: its drop reports end once it is gone")
    func destinationKeepsNoConsent() async throws {
        let recorder = InMemoryDestination()
        func deliverOne() async throws -> any AsyncSequence<ConsentDropReport, Never> {
            let consent = Consent([.analytics: .granted])
            let tracker = Tracker(consent: consent)
            tracker.track(Viewed(number: 1))
            await tracker.finish()
            try await tracker.records.batch(strategy: .count(1)).deliver(to: recorder).execute()
            return consent.dropReports
        }

        let reports = try await deliverOne()
        var actual: [ConsentDropReport] = []
        for await report in reports {
            actual.append(report)
        }

        #expect(actual.isEmpty)
        #expect(recorder.records.count == 1)
    }
}
