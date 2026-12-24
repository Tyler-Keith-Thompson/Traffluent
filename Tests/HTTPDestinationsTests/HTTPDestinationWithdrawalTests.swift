// A denial made while a destination keeps sending a batch stops the denied records' later attempts,
// and nothing else.

import Afluent
import Destinations
import Events
import Foundation
import HTTPDestinations
import HTTPTypes
import Persistence
import PropertyBased
import Synchronization
import SystemPackage
import Testing
import Trackers
import TraffluentTestSupport

@Suite("HTTPDestination: consent withdrawn while a batch is being sent", .timeLimit(.minutes(1)))
struct HTTPDestinationWithdrawalTests {
    struct Viewed: Event, Codable, Equatable {
        var number: Int
    }

    struct AdClicked: Event, Codable, Equatable {
        static let consentCategory = ConsentCategory.advertising
        var number: Int
    }

    /// Encodes each `limit` records as a request, its body their events, joined by commas: `v1`
    /// for a `Viewed`, `a2` for an `AdClicked`.
    struct NumbersEncoder: BatchEncoder {
        static let transientStatuses: Set<TransientStatus> = []

        static func outcome(of response: HTTPTransportResponse, for request: EncodedRequest) -> ResponseOutcome {
            .delivered
        }

        var limit = 100
        var deadline: Date?

        func requests(for batch: [EventRecord]) -> BatchRequests<Never> {
            let requests = stride(from: 0, to: batch.count, by: limit).map { start in
                let records = batch[start ..< min(start + limit, batch.count)]
                let numbers = records.map { record in
                    switch record.event {
                    case let viewed as Viewed: "v\(viewed.number)"
                    case let clicked as AdClicked: "a\(clicked.number)"
                    default: "?"
                    }
                }
                return EncodedRequest(
                    body: EncodedBatch(body: Data(numbers.joined(separator: ",").utf8), contentType: "text/plain"),
                    recordIDs: records.map(\.id),
                    deadline: deadline)
            }
            return BatchRequests(requests: requests, skippedRecords: [])
        }
    }

    /// Keeps each request's body, then answers what `answer` gives its number, from 1: 200 for
    /// `true`, 503 for `false`.
    final class AnsweringTransport: HTTPTransport {
        let answer: @Sendable (Int) -> Bool
        let bodies = Mutex<[String]>([])

        init(_ answer: @escaping @Sendable (Int) -> Bool) {
            self.answer = answer
        }

        func send(_ request: HTTPRequest, body: Data) async throws(HTTPTransportError) -> HTTPTransportResponse {
            let attempt = bodies.withLock { bodies in
                bodies.append(String(decoding: body, as: UTF8.self))
                return bodies.count
            }
            return HTTPTransportResponse(head: HTTPResponse(status: answer(attempt) ? .ok : .serviceUnavailable), body: Data())
        }
    }

    /// A clock whose sleep moves it to the sleep's deadline and returns at once or, for one made
    /// held, once `release()` is called; each sleep is announced on `sleeps` as it starts.
    // Not swift-clocks' ImmediateClock or TestClock: each of their sleeps and advances starts
    // background tasks that starve under load, and TestClock.run() gives up after half a second of
    // real time (TRAF-143, TRAF-199).
    final class AdvancingClock: Clock, Sendable {
        struct Instant: InstantProtocol {
            var offset: Duration

            func advanced(by duration: Duration) -> Instant {
                Instant(offset: offset + duration)
            }

            func duration(to other: Instant) -> Duration {
                other.offset - offset
            }

            static func < (lhs: Instant, rhs: Instant) -> Bool {
                lhs.offset < rhs.offset
            }
        }

        let current = Mutex(Instant(offset: .zero))
        let (sleeps, slept) = AsyncStream.makeStream(of: Void.self)
        let (hold, holding) = AsyncStream.makeStream(of: Void.self)

        init(isHeld: Bool = false) {
            if !isHeld {
                release()
            }
        }

        var now: Instant { current.withLock { $0 } }
        var minimumResolution: Duration { .zero }

        func release() {
            holding.finish()
        }

        func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            slept.yield()
            for await _ in hold {}
            try Task.checkCancellation()
            current.withLock { $0 = max($0, deadline) }
        }
    }

    @Test("A batch denied while it waits to be sent again is sent no more by any destination, is forgotten by its store and is reported once")
    func deniedWhileWaiting() async throws {
        let directory = FilePath(NSTemporaryDirectory()).appending("HTTPDestinationWithdrawalTests-\(UUID().uuidString)")
        let reopened = FilePath(directory.string + "-reopened")
        defer {
            try? FileManager.default.removeItem(atPath: directory.string)
            try? FileManager.default.removeItem(atPath: reopened.string)
        }
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        // One each, as each announces its own destination's wait.
        let firstClock = AdvancingClock(isHeld: true)
        let secondClock = AdvancingClock(isHeld: true)
        let consent = Consent([.analytics: .granted])
        let reports = consent.dropReports
        let store = try SegmentStore(events: [Viewed.self, AdClicked.self], directory: directory)
        let time = Date(timeIntervalSince1970: 1)
        let tracker = Tracker(store: store, consent: consent, now: { time })
        // A second attempt would succeed, so a batch wrongly sent again ends the delivery, with its
        // body among those compared, rather than being retried for good.
        let first = AnsweringTransport { attempt in attempt > 1 }
        let second = AnsweringTransport { attempt in attempt > 1 }
        let delivery = tracker.records.batch(strategy: .count(2)).deliver(
            to: HTTPDestination(endpoint: endpoint, transport: first, encoder: NumbersEncoder(), backoff: ExponentialBackoff(jitter: .none), clock: firstClock),
            HTTPDestination(endpoint: endpoint, transport: second, encoder: NumbersEncoder(), backoff: ExponentialBackoff(jitter: .none), clock: secondClock)
                .redactingSensitiveValues())
        let expectedBodies = ["v1,v2"]
        // Its count is both destinations' if the second reported them again.
        let expectedReports: [ConsentDropReport] = [
            .denied(category: .analytics, recordCount: 2, timestamps: time ... time),
            .denied(category: .functional, recordCount: 1, timestamps: time ... time),
        ]
        var firstSleeps = firstClock.sleeps.makeAsyncIterator()
        var secondSleeps = secondClock.sleeps.makeAsyncIterator()
        tracker.track(Viewed(number: 1))
        tracker.track(Viewed(number: 2))
        let running = Task { try await delivery.execute() }
        _ = await firstSleeps.next()
        _ = await secondSleeps.next()

        consent.deny(.analytics)
        await tracker.finish()
        firstClock.release()
        secondClock.release()
        try await running.value
        struct Opened: Event {
            static let consentCategory = ConsentCategory.functional
        }
        let last = Tracker(consent: consent, now: { time })
        last.track(Opened())
        consent.deny(.functional)
        await last.finish()

        var iterator = reports.makeAsyncIterator()
        var actualReports: [ConsentDropReport] = []
        while actualReports.count < expectedReports.count, let report = await iterator.next() {
            actualReports.append(report)
        }
        try FileManager.default.copyItem(atPath: directory.string, toPath: reopened.string)
        let recovered = try SegmentStore(events: [Viewed.self, AdClicked.self], directory: reopened).takeRecoveredRecords()
        #expect(first.bodies.withLock { $0 } == expectedBodies)
        #expect(second.bodies.withLock { $0 } == expectedBodies)
        #expect(actualReports == expectedReports)
        #expect(store.pendingRecordCount == 0)
        #expect(recovered.isEmpty)
    }

    @Test("A mixed batch's granted records are sent on without the denied ones, and later batches follow")
    func mixedBatch() async throws {
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let tracker = Tracker(consent: consent)
        // Denied during the first attempt, which fails; the second fails too.
        let transport = AnsweringTransport { attempt in
            if attempt == 1 {
                consent.deny(.advertising)
            }
            return attempt > 2
        }
        let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(), clock: AdvancingClock())
        let expected = ["v1,a2,v3", "v1,v3", "v1,v3", "v4,v5,v6"]

        tracker.track(Viewed(number: 1))
        tracker.track(AdClicked(number: 2))
        for number in 3 ... 6 {
            tracker.track(Viewed(number: number))
        }
        await tracker.finish()
        try await tracker.records.batch(strategy: .count(3)).deliver(to: sut).execute()

        #expect(transport.bodies.withLock { $0 } == expected)
    }

    @Test("Of a batch of several requests, those not sent yet leave the denied records out, and one that arrived isn't reported as dropped")
    func laterRequests() async throws {
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let reports = consent.dropReports
        let time = Date(timeIntervalSince1970: 1)
        let tracker = Tracker(consent: consent, now: { time })
        let transport = AnsweringTransport { attempt in
            if attempt == 1 {
                consent.deny(.advertising)
            }
            return true
        }
        let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(limit: 2), clock: AdvancingClock())
        let expected = ["a1,v2", "v4", "v5"]
        let expectedReport = ConsentDropReport.denied(category: .advertising, recordCount: 1, timestamps: time ... time)

        tracker.track(AdClicked(number: 1))
        tracker.track(Viewed(number: 2))
        tracker.track(AdClicked(number: 3))
        tracker.track(Viewed(number: 4))
        tracker.track(Viewed(number: 5))
        await tracker.finish()
        try await tracker.records.batch(strategy: .count(5)).deliver(to: sut).execute()

        var iterator = reports.makeAsyncIterator()
        let actualReport = await iterator.next()
        #expect(transport.bodies.withLock { $0 } == expected)
        #expect(actualReport == expectedReport)
    }

    @Test("A grant after the denial doesn't bring the batch back")
    func grantedAgain() async throws {
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent)
        let transport = AnsweringTransport { attempt in
            if attempt == 1 {
                consent.deny(.analytics)
                consent.grant(.analytics)
            }
            return attempt > 1
        }
        let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(), clock: AdvancingClock())
        let expected = ["v1"]

        tracker.track(Viewed(number: 1))
        await tracker.finish()
        try await tracker.records.batch(strategy: .count(1)).deliver(to: sut).execute()

        #expect(transport.bodies.withLock { $0 } == expected)
    }

    @Test("A record both denied and past its deadline is the consent's drop, not a missed deadline")
    func deniedPastDeadline() async throws {
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let tracker = Tracker(consent: consent)
        let deadline = Date(timeIntervalSince1970: 100)
        let wallClock = Mutex(deadline)
        let transport = AnsweringTransport { _ in
            consent.deny(.advertising)
            wallClock.withLock { $0 = deadline.addingTimeInterval(1) }
            return true
        }
        let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(limit: 1, deadline: deadline), clock: AdvancingClock(), now: { wallClock.withLock { $0 } })
        let reports = sut.dropReports
        let expected = ["v1"]

        tracker.track(Viewed(number: 1))
        tracker.track(AdClicked(number: 2))
        tracker.track(Viewed(number: 3))
        await tracker.finish()
        let records = Mutex<[EventRecord]>([])
        let batches = tracker.records.batch(strategy: .count(3)).map { batch in
            records.withLock { $0 = batch }
            return batch
        }
        try await batches.deliver(to: sut).execute()

        var iterator = reports.makeAsyncIterator()
        let actualReport = await iterator.next()
        let expectedReport = HTTPDropReport<Never>.deadlineExceeded(deadline: deadline, recordIDs: [records.withLock { $0[2].id }])
        #expect(transport.bodies.withLock { $0 } == expected)
        // The first report names the third record, so the denied second made none.
        #expect(actualReport == expectedReport)
    }

    @Test("Denied during an attempt that fails past the deadline, a record is the consent's drop, and only the granted ones miss the deadline")
    func deniedAsDeadlinePasses() async throws {
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let consentReports = consent.dropReports
        let time = Date(timeIntervalSince1970: 1)
        let tracker = Tracker(consent: consent, now: { time })
        let deadline = Date(timeIntervalSince1970: 100)
        let wallClock = Mutex(deadline)
        let transport = AnsweringTransport { _ in
            consent.deny(.advertising)
            wallClock.withLock { $0 = deadline.addingTimeInterval(1) }
            return false
        }
        let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(deadline: deadline), clock: AdvancingClock(), now: { wallClock.withLock { $0 } })
        let reports = sut.dropReports
        let expected = ["a1,v2"]
        let expectedConsentReport = ConsentDropReport.denied(category: .advertising, recordCount: 1, timestamps: time ... time)

        tracker.track(AdClicked(number: 1))
        tracker.track(Viewed(number: 2))
        await tracker.finish()
        let records = Mutex<[EventRecord]>([])
        let batches = tracker.records.batch(strategy: .count(2)).map { batch in
            records.withLock { $0 = batch }
            return batch
        }
        try await batches.deliver(to: sut).execute()

        var iterator = reports.makeAsyncIterator()
        let actualReport = await iterator.next()
        var consentIterator = consentReports.makeAsyncIterator()
        let actualConsentReport = await consentIterator.next()
        let expectedReport = HTTPDropReport<Never>.deadlineExceeded(deadline: deadline, recordIDs: [records.withLock { $0[1].id }])
        #expect(transport.bodies.withLock { $0 } == expected)
        #expect(actualReport == expectedReport)
        #expect(actualConsentReport == expectedConsentReport)
    }

    @Test("A delivery cancelled after a denial, while the batch waits to be sent again, leaves its records in the store")
    func cancelledAfterDenial() async throws {
        let directory = FilePath(NSTemporaryDirectory()).appending("HTTPDestinationWithdrawalTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: directory.string) }
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let clock = AdvancingClock(isHeld: true)
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let store = try SegmentStore(events: [Viewed.self, AdClicked.self], directory: directory)
        let tracker = Tracker(store: store, consent: consent)
        let transport = AnsweringTransport { _ in false }
        let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(), clock: clock)
        let delivery = tracker.records.batch(strategy: .count(2)).deliver(to: sut)
        let expected = ["v1,a2"]
        let expectedPending = 2
        var sleeps = clock.sleeps.makeAsyncIterator()
        tracker.track(Viewed(number: 1))
        tracker.track(AdClicked(number: 2))
        let running = Task { try await delivery.execute() }
        _ = await sleeps.next()

        consent.deny(.advertising)
        running.cancel()
        _ = try? await running.value
        await tracker.finish()

        #expect(transport.bodies.withLock { $0 } == expected)
        #expect(store.pendingRecordCount == expectedPending)
    }

    /// Starts a task on its first batch that runs until `ending` ends, as a vendor's SDK may.
    struct TaskStartingDestination: Destination {
        let ending: AsyncStream<Void>

        func receive(_ batch: [EventRecord]) async {
            Task { for await _ in ending {} }
        }
    }

    @Test("A task a destination starts while it receives, and that outlives it, doesn't keep the consent: its drop reports end once it is gone")
    func startedTaskKeepsNoConsent() async throws {
        let (ending, end) = AsyncStream.makeStream(of: Void.self)
        defer { end.finish() }
        func deliverOne() async throws -> any AsyncSequence<ConsentDropReport, Never> {
            let consent = Consent([.analytics: .granted])
            let tracker = Tracker(consent: consent)
            tracker.track(Viewed(number: 1))
            await tracker.finish()
            try await tracker.records.batch(strategy: .count(1)).deliver(to: TaskStartingDestination(ending: ending)).execute()
            return consent.dropReports
        }

        let reports = try await deliverOne()
        var actual: [ConsentDropReport] = []
        for await report in reports {
            actual.append(report)
        }

        #expect(actual.isEmpty)
    }

    @Test("A batch read back from the store after a full buffer dropped it leaves out the records denied while it is retried")
    func readBackBatch() async throws {
        let directory = FilePath(NSTemporaryDirectory()).appending("HTTPDestinationWithdrawalTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: directory.string) }
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        let consent = Consent([.analytics: .granted, .advertising: .granted])
        let store = try SegmentStore(events: [Viewed.self, AdClicked.self], directory: directory)
        let tracker = Tracker(store: store, consent: consent)
        // The third request is the batch the buffer dropped, read back; its first attempt fails.
        let transport = AnsweringTransport { attempt in
            if attempt == 3 {
                consent.deny(.advertising)
            }
            return attempt != 3
        }
        let entered = SingleValueSubject<Void>()
        let gate = SingleValueSubject<Void>()
        let sut = GatedDestination(base: HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(), clock: AdvancingClock()), entered: entered, gate: gate)
        let delivery = try tracker.records.batch(strategy: .count(2)).deliver(to: sut, batchBufferLimit: 1)
        let drops = delivery.bufferDropReports
        let expected = ["v1,a2", "v5,a6", "v3,a4", "v3"]

        let running = Task { try await delivery.execute() }
        tracker.track(Viewed(number: 1))
        tracker.track(AdClicked(number: 2))
        try await entered.execute()
        for number in [3, 5] {
            tracker.track(Viewed(number: number))
            tracker.track(AdClicked(number: number + 1))
        }
        var dropped = drops.makeAsyncIterator()
        _ = await dropped.next()
        try gate.send()
        await tracker.finish()
        try await running.value

        #expect(transport.bodies.withLock { $0 } == expected)
        #expect(store.pendingRecordCount == 0)
    }

    /// Holds its first batch, once announced on `entered`, until `gate` opens, then hands `base`
    /// that one and every later one.
    struct GatedDestination<Base: Destination>: Destination {
        let base: Base
        let entered: SingleValueSubject<Void>
        let gate: SingleValueSubject<Void>

        func receive(_ batch: [EventRecord]) async {
            try? entered.send()
            try? await gate.execute()
            await base.receive(batch)
        }
    }

    @Test("Whichever attempts fail, and whenever a category is denied, each request holds what a naive model sends", .tags(.randomized))
    func matchesModel() async throws {
        let endpoint = try #require(URL(string: "https://collector.example.com/batches"))
        // Records by whether they are advertising; attempts by whether they fail, those past the end
        // succeeding; the attempt that denies advertising (0 for none); records per request.
        await propertyCheck(count: 200, input: Gen.bool.array(of: 1 ... 12), Gen.bool.array(of: 0 ... 8), Gen.int(in: 0 ... 8), Gen.int(in: 1 ... 5)) { advertising, failures, denial, limit in
            var requests: [[String]] = []
            for (number, isAdvertising) in advertising.enumerated() {
                if number.isMultiple(of: limit) {
                    requests.append([])
                }
                requests[requests.count - 1].append(isAdvertising ? "a\(number)" : "v\(number)")
            }
            var expected: [String] = []
            for request in requests {
                var isDelivered = false
                while !isDelivered {
                    let isDenied = denial > 0 && expected.count >= denial
                    let sent = request.filter { !isDenied || $0.hasPrefix("v") }
                    guard !sent.isEmpty else { break }
                    expected.append(sent.joined(separator: ","))
                    isDelivered = expected.count > failures.count || !failures[expected.count - 1]
                }
            }
            let consent = Consent([.analytics: .granted, .advertising: .granted])
            let tracker = Tracker(consent: consent)
            let transport = AnsweringTransport { attempt in
                if attempt == denial {
                    consent.deny(.advertising)
                }
                return attempt > failures.count || !failures[attempt - 1]
            }
            let sut = HTTPDestination(endpoint: endpoint, transport: transport, encoder: NumbersEncoder(limit: limit), clock: AdvancingClock())

            for (number, isAdvertising) in advertising.enumerated() {
                if isAdvertising {
                    tracker.track(AdClicked(number: number))
                } else {
                    tracker.track(Viewed(number: number))
                }
            }
            await tracker.finish()
            try await tracker.records.batch(strategy: .count(advertising.count)).deliver(to: sut).execute()

            #expect(transport.bodies.withLock { $0 } == expected)
        }
    }
}
