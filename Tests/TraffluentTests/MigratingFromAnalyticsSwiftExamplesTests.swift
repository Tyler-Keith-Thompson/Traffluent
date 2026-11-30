// The examples of the "Migrating from analytics-swift" article
// (Sources/Traffluent/Traffluent.docc/MigratingFromAnalyticsSwift.md), verbatim, so the article
// cannot drift from the code. The `Tracker.bootstrap` example is in
// MigratingFromAnalyticsSwiftExamplesExitTests.swift, as an exit test.

import DestinationTesting
import Foundation
import Instrumentation
import SegmentSpecEncoding
import Testing
import TrackerTesting
import TrackingPlans
import Traffluent

// Private: its events share their names with other events of this test target, and @Event
// leaves a private type's events out of the link check of names (DefiningEvents, Limits).
@Suite("Migrating from analytics-swift examples", .timeLimit(.minutes(1)))
private struct MigratingFromAnalyticsSwiftExamplesTests {
    @Event(name: "Product Added")
    struct ProductAdded {
        var sku: String
        var quantity: Int
    }

    enum StoreRegionKey: ServiceContextKey {
        typealias Value = String
    }

    @Test("A track call's name and properties become an event type named as the call was")
    func events() async {
        let expectedNames = ["Product Added"]
        let expectedProperties = ["sku", "quantity"]

        let actual = await withRecordingTracker {
            // analytics.track(name: "Product Added", properties: ["sku": "canvas-tote", "quantity": 1])
            Tracker.current.track(ProductAdded(sku: "canvas-tote", quantity: 1))
        }

        #expect(actual.names == expectedNames)
        #expect(ProductAdded.schema.properties.map(\.name) == expectedProperties)
    }

    @Test("withTracker binds another tracker for its scope")
    func withTrackerBindsForItsScope() async throws {
        let expected = ["canvas-tote"]

        let previewTracker = Tracker()
        withTracker(previewTracker) {
            Tracker.current.track(ProductAdded(sku: "canvas-tote", quantity: 1))  // tracked by previewTracker
        }
        await previewTracker.finish()

        var actual: [String] = []
        for await record in previewTracker.records {
            actual.append((record.event as? ProductAdded)?.sku ?? "")
        }
        #expect(actual == expected)
    }

    @Test("An enricher on the tracker sets its key on every record's context")
    func enricher() async throws {
        let memory = InMemoryDestination()
        let expected: String? = "eu-west"

        let storeRegion = Enricher { context in
            context[StoreRegionKey.self] = "eu-west"
        }
        let tracker = Tracker(enrichers: [.sessions(), .application(), .device(), storeRegion])
        let delivery = tracker.records.batch().deliver(to: memory)
        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 1))
        await tracker.finish()
        try await delivery.execute()

        let record = try #require(memory.records.first { $0.event is ProductAdded })
        #expect(record.context[StoreRegionKey.self] == expected)
    }

    @Test("Denying analytics stops collecting its events, and keeps those delivered before")
    func consentDenied() async throws {
        let memory = InMemoryDestination()
        let expected = [1]

        let consent = Consent([.analytics: .granted])  // the decisions the app saved
        let tracker = Tracker(consent: consent, enrichers: [.sessions()])
        let delivery = tracker.records.batch().deliver(to: memory)
        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 1))
        await tracker.flush()
        consent.deny(.analytics)  // the user opts out: analytics events are no longer collected
        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 2))
        await tracker.finish()
        try await delivery.execute()

        let actual = memory.events(of: ProductAdded.self).map(\.quantity)
        #expect(actual == expected)
    }

    @Test("Running both: the Segment destination is made from a plan of the events moved over")
    func runningBoth() async throws {
        let writeKey = "testwritekey"
        let expected = ["Product Added", ScreenViewed.name, SessionStarted.name, SessionEnded.name]

        let plan = try TrackingPlan(schemas: [
            ProductAdded.schema,
            ScreenViewed.schema,
            SessionStarted.schema,
            SessionEnded.schema,
        ])
        let segment = try HTTPDestination.segment(
            writeKey: writeKey,  // the source's, as analytics-swift is configured with
            region: .us,  // or .eu, where the workspace is
            plan: plan)
        let tracker = Tracker(enrichers: [.sessions(), .application(), .device(), .operatingSystem(), .locale(), .network()])
        let delivery = tracker.records.batch().deliver(to: segment)

        // Nothing is tracked, so nothing is sent and the example runs without a network.
        await tracker.finish()
        try await delivery.execute()

        let actual = plan.schemas.map(\.name)
        #expect(Set(actual) == Set(expected))
    }

    @Test("A moved event reaches Segment as the article says: an anonymous track call under its name, properties by name, the session as anonymousId, and no userId, sentAt, library or own context key")
    func callShape() async throws {
        let transport = ScriptedTransport([.status(.ok)])
        let plan = try TrackingPlan(schemas: [ProductAdded.schema, SessionStarted.schema, SessionEnded.schema])
        let segment = try HTTPDestination.segment(writeKey: "testwritekey", region: .us, plan: plan, transport: transport)
        let memory = InMemoryDestination()
        let storeRegion = Enricher { context in
            context[StoreRegionKey.self] = "eu-west"
        }
        let tracker = Tracker(enrichers: [.sessions(), .locale(), storeRegion])
        let delivery = tracker.records.batch().deliver(to: segment, memory)
        let expectedPropertyNames: Set<String> = ["sku", "quantity"]
        let expectedSKU = "canvas-tote"
        let expectedQuantity = 1
        let expectedIP = "0.0.0.0"
        let expectedType = "track"

        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 1))
        await tracker.finish()
        try await delivery.execute()

        let record = try #require(memory.records.first { $0.event is ProductAdded })
        let session = try #require(record.context[SessionKey.self])
        let request = try #require(transport.requests.first)
        let calls = try #require((try JSONSerialization.jsonObject(with: request.body) as? [String: Any])?["batch"] as? [[String: Any]])
        let call = try #require(calls.first { $0["event"] as? String == "Product Added" })
        let context = try #require(call["context"] as? [String: Any])
        let properties = try #require(call["properties"] as? [String: Any])
        #expect(call["type"] as? String == expectedType)
        #expect(call["anonymousId"] as? String == session.uuidString.lowercased())
        #expect(call["messageId"] as? String == record.id.uuidString.lowercased())
        #expect(Set(properties.keys) == expectedPropertyNames)
        #expect(properties["sku"] as? String == expectedSKU)
        #expect(properties["quantity"] as? Int == expectedQuantity)
        #expect(call["userId"] == nil)
        #expect(call["sentAt"] == nil)
        #expect(context["ip"] as? String == expectedIP)
        #expect(context["locale"] != nil)
        #expect(context["library"] == nil)
        #expect(!context.keys.contains { $0.localizedCaseInsensitiveContains("region") })
    }
}
