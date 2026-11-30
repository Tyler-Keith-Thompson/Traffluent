#if canImport(PostHog)
import EventMacros
import Events
import Destinations
import Foundation
import Instrumentation
import Mockable
import PostHogSDKDestination
import Testing
import Trackers
import TrackingPlans

@Event(name: "order_placed")
private struct OrderPlaced {
    var total: Double
    var itemCount: Int
    var coupon: String?
    var email: Sensitive<String>
}

@Event(name: "cart_viewed")
private struct CartViewed {
    var itemCount: Int
}

@Suite("PostHogDestination", .timeLimit(.minutes(1)))
struct PostHogDestinationTests {
    @Test("Each record is one capture under its session, at its time, with its properties and no person profile")
    func captureOfARecord() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let session = try #require(UUID(uuidString: "0192F2A4-1B2C-7D3E-8F40-5A6B7C8D9E0F"))
        var context = ServiceContext.topLevel
        context[SessionKey.self] = session
        let timestamp = Date(timeIntervalSince1970: 1_790_000_000)
        let record = EventRecord(
            event: OrderPlaced(total: 42.5, itemCount: 3, coupon: nil, email: Sensitive("shopper@example.com")),
            timestamp: timestamp, sourceLocation: nil, context: context)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [OrderPlaced.schema]))
        let expectedName = "order_placed"
        let expectedDistinctID = "0192f2a4-1b2c-7d3e-8f40-5a6b7c8d9e0f"
        let expectedProperties: NSDictionary = [
            "total": 42.5, "itemCount": 3, "coupon": NSNull(),
            "$session_id": "0192f2a4-1b2c-7d3e-8f40-5a6b7c8d9e0f", "$geoip_disable": true,
        ]
        let expectedOptions: NSDictionary = ["process_person_profile": false]

        await sut.receive([record])

        verify(postHog).capture(
            .value(expectedName),
            distinctId: .value(expectedDistinctID),
            properties: .matching { NSDictionary(dictionary: $0).isEqual(expectedProperties) },
            timestamp: .value(timestamp),
            options: .matching { NSDictionary(dictionary: $0).isEqual(expectedOptions) }
        ).called(.once)
    }

    @Test("Receiving a batch captures its records without asking the SDK to upload")
    func noFlushPerBatch() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let timestamp = Date(timeIntervalSince1970: 1_790_000_000)
        let batch = [
            EventRecord(event: CartViewed(itemCount: 1), timestamp: timestamp, sourceLocation: nil),
            EventRecord(event: CartViewed(itemCount: 2), timestamp: timestamp, sourceLocation: nil),
        ]
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))
        let expectedCaptureCount = 2

        await sut.receive(batch)

        verify(postHog)
            .capture(.any, distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.exactly(expectedCaptureCount))
            .flush().called(.never)
    }

    @Test("A finished delivery captures every batch and asks the SDK to upload once")
    func flushOnceWhenFinished() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let tracker = Tracker()
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))
        let delivery = tracker.records.batch(strategy: .count(2)).deliver(to: sut)
        let expectedCaptureCount = 3

        for itemCount in 1 ... 3 {
            tracker.track(CartViewed(itemCount: itemCount))
        }
        await tracker.finish()
        try await delivery.execute()

        verify(postHog)
            .capture(.any, distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.exactly(expectedCaptureCount))
            .flush().called(.once)
    }

    @Test("Finishing the destination asks the SDK to upload what it queued")
    func finishFlushes() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))

        await sut.finish()

        verify(postHog).flush().called(.once)
    }

    @Test("An SDK set up opted out is opted in by the first batch, which consent has let through")
    func optInOnFirstBatch() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(true)
        let record = EventRecord(event: CartViewed(itemCount: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))

        await sut.receive([record])

        verify(postHog).optIn().called(.once)
    }

    @Test("An SDK already opted in isn't opted in again")
    func noOptInWhenOptedIn() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let record = EventRecord(event: CartViewed(itemCount: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))

        await sut.receive([record])

        verify(postHog).optIn().called(.never)
    }

    @Test("A Sensitive value is never captured, though the tracker's records reveal it")
    func sensitiveValueLeftOut() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let tracker = Tracker()
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [OrderPlaced.schema]))
        let delivery = tracker.records.batch().deliver(to: sut)
        let sensitiveProperty = "email"

        tracker.track(OrderPlaced(total: 1, itemCount: 1, coupon: nil, email: Sensitive("shopper@example.com")))
        await tracker.finish()
        try await delivery.execute()

        verify(postHog).capture(
            .any,
            distinctId: .any,
            properties: .matching { $0[sensitiveProperty] == nil },
            timestamp: .any,
            options: .any
        ).called(.once)
    }

    @Test("A record with no session is captured under its own identifier, with no $session_id")
    func sessionlessRecord() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let id = try #require(UUID(uuidString: "6F1C2B3A-4D5E-4F60-8172-93A4B5C6D7E8"))
        let record = EventRecord(id: id, event: CartViewed(itemCount: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))
        let expectedDistinctID = "6f1c2b3a-4d5e-4f60-8172-93a4b5c6d7e8"
        let sessionProperty = "$session_id"

        await sut.receive([record])

        verify(postHog).capture(
            .any,
            distinctId: .value(expectedDistinctID),
            properties: .matching { $0[sessionProperty] == nil },
            timestamp: .any,
            options: .any
        ).called(.once)
    }

    @Test("A record whose event the plan doesn't describe is left out, and the rest of the batch is captured")
    func unknownEventLeftOut() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        given(postHog).isOptOut().willReturn(false)
        let timestamp = Date(timeIntervalSince1970: 0)
        let batch = [
            EventRecord(event: OrderPlaced(total: 1, itemCount: 1, coupon: nil, email: Sensitive("a@example.com")), timestamp: timestamp, sourceLocation: nil),
            EventRecord(event: CartViewed(itemCount: 1), timestamp: timestamp, sourceLocation: nil),
        ]
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]))
        let expectedName = "cart_viewed"
        let unknownName = "order_placed"

        await sut.receive(batch)

        verify(postHog)
            .capture(.value(expectedName), distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.once)
            .capture(.value(unknownName), distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.never)
    }
}
#endif
