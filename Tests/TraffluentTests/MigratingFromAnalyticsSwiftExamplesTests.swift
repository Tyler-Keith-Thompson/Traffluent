// The examples of the "Migrating from analytics-swift" article
// (Sources/Traffluent/Traffluent.docc/MigratingFromAnalyticsSwift.md), verbatim, so the article
// cannot drift from the code. The `Tracker.bootstrap` example is in
// MigratingFromAnalyticsSwiftExamplesExitTests.swift, as an exit test, and the "Running both
// during the move" example, which sends through the Segment example, is in the Examples package
// (Examples/Tests/SegmentSpecEncodingTests/MigratingFromAnalyticsSwiftExamplesTests.swift).

import Foundation
import Instrumentation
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

    @Test("Denying analytics stops its events, those not yet delivered included, until it is granted again")
    func consentDenied() async throws {
        let memory = InMemoryDestination()
        let expected = [3]

        let consent = Consent([.analytics: .granted])  // the decisions the app saved
        let tracker = Tracker(consent: consent, enrichers: [.sessions()])
        let delivery = tracker.records.batch().deliver(to: memory)
        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 1))
        await tracker.flush()
        consent.deny(.analytics)  // the user opts out: analytics events are no longer collected
        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 2))
        consent.grant(.analytics)
        tracker.track(ProductAdded(sku: "canvas-tote", quantity: 3))
        await tracker.finish()
        try await delivery.execute()

        let actual = memory.events(of: ProductAdded.self).map(\.quantity)
        #expect(actual == expected)
    }
}
