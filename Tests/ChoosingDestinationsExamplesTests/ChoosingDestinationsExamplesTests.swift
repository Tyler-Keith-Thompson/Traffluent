// The examples of the "Choosing Destinations" article
// (Sources/Traffluent/Traffluent.docc/ChoosingDestinations.md), verbatim, so the article cannot
// drift from the code.

import Foundation
import GoogleAnalyticsEncoding
import Instrumentation
import Testing
import TrackingPlans
import Traffluent

@Suite("Choosing destinations examples", .timeLimit(.minutes(1)))
struct ChoosingDestinationsExamplesTests {
    @Event
    struct SignedIn {
        var email: Sensitive<String>
    }

    @Event
    struct SignedUp {
        var plan: String
    }

    @Test("Hearing about batches a full buffer drops")
    func bufferDrops() async throws {
        let collector = InMemoryDestination()
        let tracker = Tracker()
        let delivery = tracker.records.batch().deliver(to: collector)
        let bufferDrops = delivery.bufferDropReports
        let watching = Task {
            for await drop in bufferDrops where drop.storedRecordCount < drop.recordCount {
                print("Lost \(drop.recordCount - drop.storedRecordCount) events tracked from \(drop.timestamps.lowerBound)")
            }
        }

        tracker.track(SignedUp(plan: "pro"))
        await tracker.finish()
        try await delivery.execute()
        // A cancelled read of the reports ends the watching task, as the delivery is still here.
        watching.cancel()
        await watching.value
        let expected = ["pro"]

        #expect(collector.events(of: SignedUp.self).map(\.plan) == expected)
    }

    @Test("Sensitive values and call sites")
    func sensitiveValuesAndCallSites() async throws {
        let backend = InMemoryDestination()
        let vendor = InMemoryDestination()
        let tracker = Tracker()
        let delivery = tracker.records.batch().deliver(
            to: backend,
            vendor.redactingSensitiveValues().droppingCallSite()
        )
        tracker.track(SignedIn(email: Sensitive("ada@example.com")))
        await tracker.finish()
        try await delivery.execute()
        let event = backend.events(of: SignedIn.self)[0]
        let email = backend.records[0].reveal(event.email)    // "ada@example.com"
        let redacted = vendor.records[0].reveal(event.email)  // nil
        let callSite = vendor.records[0].sourceLocation       // nil

        #expect(email == "ada@example.com")
        #expect(redacted == nil)
        #expect(callSite == nil)
    }

    enum RegionKey: ServiceContextKey {
        typealias Value = String
    }

    @Test("Context for one destination")
    func contextForOneDestination() async throws {
        let backend = InMemoryDestination()
        let vendor = InMemoryDestination()
        let tracker = Tracker()
        let delivery = tracker.records.batch().deliver(
            to: backend.enriched(by: Enricher { $0[RegionKey.self] = "eu-west" }),
            vendor
        )
        tracker.track(SignedUp(plan: "pro"))
        await tracker.finish()
        try await delivery.execute()
        let region = backend.records[0].context[RegionKey.self]       // "eu-west"
        let vendorRegion = vendor.records[0].context[RegionKey.self]  // nil

        #expect(region == "eu-west")
        #expect(vendorRegion == nil)
    }
}

// Declares no event: this target's other suites have, and the list-free TrackingPlan() discovers
// them, so a second `signed_up` would make it throw. The app's half of the collector route to
// Google Analytics; the collector's environment block beside it is shell, which no test compiles.
@Suite("Choosing destinations examples: Google Analytics through the collector", .timeLimit(.minutes(1)))
struct ChoosingDestinationsGoogleAnalyticsCollectorExamplesTests {
    @Test("Google Analytics through the collector")
    func googleAnalyticsThroughTheCollector() async throws {
        let collectorURL = try #require(URL(string: "https://collector.example.com/v1/batches"))
        let apiKey = "k3y"
        let memory = InMemoryDestination()
        let recording = Tracker(enrichers: [.sessions()])
        let recordingDelivery = recording.records.batch().deliver(to: memory)
        recording.track(ChoosingDestinationsExamplesTests.SignedUp(plan: "pro"))
        await recording.finish()
        try await recordingDelivery.execute()

        let plan = try TrackingPlan()
        let collector = HTTPDestination(
            endpoint: collectorURL,  // https://collector.example.com/v1/batches
            headerFields: [.authorization: "Bearer \(apiKey)"],  // the collector's API key, not Google's
            encoder: CollectorBatchEncoder(plan: plan))
        // The sessions enricher gives each record the session the collector sends as its client_id.
        let tracker = Tracker(enrichers: [.sessions()])
        let delivery = tracker.records.batch().deliver(to: collector)

        // Nothing is tracked through `tracker`, so nothing is sent and the example runs without a
        // network. An encoder of the same plan is checked against the recorded batch instead: each
        // record carries the session the collector forwards as its client_id.
        await tracker.finish()
        try await delivery.execute()
        let encoded = CollectorBatchEncoder(plan: plan).batch(of: memory.records)
        let body = try #require(encoded.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body.body) as? [String: Any])
        let records = try #require(json["records"] as? [[String: Any]])
        let context = try #require(records.first?["context"] as? [String: Any])
        let session = try #require(memory.records.first?.context[SessionKey.self])
        let expectedSession = session.uuidString
        let expectedCount = memory.records.count

        #expect(encoded.skippedRecords.isEmpty)
        #expect(records.count == expectedCount)
        #expect(context["session"] as? String == expectedSession)
    }
}

// The one `signed_up` event of this target, which the list-free TrackingPlan() discovers: a second
// would make it throw. The factory is compiled for macOS and Linux alone, as is the example.
#if os(macOS) || os(Linux)
@Suite("Choosing destinations examples: Google Analytics", .timeLimit(.minutes(1)))
struct ChoosingDestinationsGoogleAnalyticsExamplesTests {
    @Event(name: "signed_up")
    struct SignedUp {
        var plan: String
    }

    @Test("Google Analytics")
    func googleAnalytics() async throws {
        let measurementID = "G-TEST000000"
        let apiSecret = "testapisecret"

        let plan = try TrackingPlan()
        let googleAnalytics = try HTTPDestination.googleAnalytics(
            measurementID: measurementID,  // the web or data stream's, G-…
            apiSecret: apiSecret,  // from the server's configuration, never an app's
            region: .global,  // or .eu, to have Google collect the data in the EU
            plan: plan)
        // A server tracking its own events: its sessions are the server's.
        let tracker = Tracker(enrichers: [.sessions()])
        let delivery = tracker.records.batch().deliver(to: googleAnalytics)

        // Nothing is tracked, so nothing is sent and the example runs without a network.
        await tracker.finish()
        try await delivery.execute()
        let expected = ["signed_up", SessionStarted.name, SessionEnded.name]
        let actual = plan.schemas.map(\.name)

        #expect(expected.allSatisfy(actual.contains))
    }
}
#endif
