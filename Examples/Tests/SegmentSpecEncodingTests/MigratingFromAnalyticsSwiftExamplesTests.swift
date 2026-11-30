// The "Running both during the move" example of the "Migrating from analytics-swift" article
// (Sources/Traffluent/Traffluent.docc/MigratingFromAnalyticsSwift.md), verbatim, so the article
// cannot drift from the code, and what the article says Segment receives. The article's other
// examples are pinned in Tests/TraffluentTests.

import Destinations
import DestinationTesting
import EventMacros
import Foundation
import HTTPDestinations
import Instrumentation
import SegmentSpecEncoding
import Sessions
import StandardContext
import SwiftUITracking
import Testing
import Trackers
import TrackingPlans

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
