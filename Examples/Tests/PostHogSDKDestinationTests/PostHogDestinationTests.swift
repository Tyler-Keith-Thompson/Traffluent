#if canImport(PostHog)
import EventMacros
import Events
import Destinations
import Foundation
import Instrumentation
import Mockable
import PostHogSDKDestination
import Synchronization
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
    /// The names of the SDK calls a mock received, in order: a class, so the mock's closures can
    /// share the `Mutex`, which can't be copied into them.
    final class CallLog: Sendable {
        let names = Mutex<[String]>([])
    }

    @Test("Each record is one capture under its session, at its time, with its properties and no person profile")
    func captureOfARecord() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let session = try #require(UUID(uuidString: "0192F2A4-1B2C-7D3E-8F40-5A6B7C8D9E0F"))
        var context = ServiceContext.topLevel
        context[SessionKey.self] = session
        let timestamp = Date(timeIntervalSince1970: 1_790_000_000)
        let record = EventRecord(
            event: OrderPlaced(total: 42.5, itemCount: 3, coupon: nil, email: Sensitive("shopper@example.com")),
            timestamp: timestamp, sourceLocation: nil, context: context)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [OrderPlaced.schema]), consent: Consent([.analytics: .granted]), category: .analytics)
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
        let timestamp = Date(timeIntervalSince1970: 1_790_000_000)
        let batch = [
            EventRecord(event: CartViewed(itemCount: 1), timestamp: timestamp, sourceLocation: nil),
            EventRecord(event: CartViewed(itemCount: 2), timestamp: timestamp, sourceLocation: nil),
        ]
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .granted]), category: .analytics)
        let expectedCaptureCount = 2

        await sut.receive(batch)

        verify(postHog)
            .capture(.any, distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.exactly(expectedCaptureCount))
            .flush().called(.never)
    }

    @Test("A finished delivery captures every batch and asks the SDK to upload once")
    func flushOnceWhenFinished() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let tracker = Tracker()
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .granted]), category: .analytics)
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
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .granted]), category: .analytics)

        await sut.finish()

        verify(postHog).flush().called(.once)
    }

    @Test("A destination opts the SDK in at once when its category is granted")
    func optInWhenGranted() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)

        _ = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .granted]), category: .analytics)

        verify(postHog)
            .optIn().called(.once)
            .optOut().called(.never)
    }

    @Test("A destination opts the SDK out at once when its category is denied")
    func optOutWhenDenied() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)

        _ = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .denied]), category: .analytics)

        verify(postHog)
            .optIn().called(.never)
            .optOut().called(.once)
    }

    @Test("A destination opts the SDK out at once while its category is undecided, whatever another category's status")
    func optOutWhenUndecided() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)

        _ = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.advertising: .granted]), category: .analytics)

        verify(postHog)
            .optIn().called(.never)
            .optOut().called(.once)
    }

    @Test("Receiving a batch opts the SDK out again while its category is denied")
    func receiveOptsOutWhenDenied() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let record = EventRecord(event: CartViewed(itemCount: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .denied]), category: .analytics)
        let expectedOptOutCount = 2

        await sut.receive([record])

        verify(postHog)
            .optIn().called(.never)
            .optOut().called(.exactly(expectedOptOutCount))
    }

    @Test("Receiving a batch after a grant opts the SDK in before capturing, though nothing follows the consent")
    func receiveOptsInBeforeCapture() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let calls = CallLog()
        given(postHog)
            .optIn().willProduce { calls.names.withLock { $0.append("optIn") } }
            .optOut().willProduce { calls.names.withLock { $0.append("optOut") } }
        when(postHog)
            .capture(.any, distinctId: .any, properties: .any, timestamp: .any, options: .any)
            .perform { calls.names.withLock { $0.append("capture") } }
        let record = EventRecord(event: CartViewed(itemCount: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        let consent = Consent()
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: consent, category: .analytics)
        consent.grant(.analytics)
        let expected = ["optOut", "optIn", "capture"]

        await sut.receive([record])
        let actual = calls.names.withLock { $0 }

        #expect(actual == expected)
    }

    @Test("Following the consent opts the SDK out on a withdrawal and in again on a grant, in order, until the tracker finishes")
    func followConsentMirrorsDecisions() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let calls = CallLog()
        // Opened by the follower's first opt-in, the status it starts from: its stream is
        // registered by then, so the decisions below reach it.
        let (following, followingStarted) = AsyncStream.makeStream(of: Void.self)
        given(postHog)
            .optIn().willProduce {
                let count = calls.names.withLock { calls in
                    calls.append("optIn")
                    return calls.count
                }
                if count == 2 {
                    followingStarted.yield()
                }
            }
            .optOut().willProduce {
                calls.names.withLock { $0.append("optOut") }
            }
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: consent, category: .analytics)
        let expected = ["optIn", "optIn", "optOut", "optIn"]

        let follower = Task { await sut.followConsent() }
        for await _ in following {
            break
        }
        consent.deny(.analytics)
        consent.grant(.analytics)
        await tracker.finish()
        await follower.value
        let actual = calls.names.withLock { $0 }

        #expect(actual == expected)
    }

    @Test("A Sensitive value is never captured, though the tracker's records reveal it")
    func sensitiveValueLeftOut() async throws {
        let postHog = MockPostHogClient(policy: .relaxedVoid)
        let tracker = Tracker()
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [OrderPlaced.schema]), consent: Consent([.analytics: .granted]), category: .analytics)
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
        let id = try #require(UUID(uuidString: "6F1C2B3A-4D5E-4F60-8172-93A4B5C6D7E8"))
        let record = EventRecord(id: id, event: CartViewed(itemCount: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .granted]), category: .analytics)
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
        let timestamp = Date(timeIntervalSince1970: 0)
        let batch = [
            EventRecord(event: OrderPlaced(total: 1, itemCount: 1, coupon: nil, email: Sensitive("a@example.com")), timestamp: timestamp, sourceLocation: nil),
            EventRecord(event: CartViewed(itemCount: 1), timestamp: timestamp, sourceLocation: nil),
        ]
        let sut = PostHogDestination(postHog: postHog, plan: try TrackingPlan(schemas: [CartViewed.schema]), consent: Consent([.analytics: .granted]), category: .analytics)
        let expectedName = "cart_viewed"
        let unknownName = "order_placed"

        await sut.receive(batch)

        verify(postHog)
            .capture(.value(expectedName), distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.once)
            .capture(.value(unknownName), distinctId: .any, properties: .any, timestamp: .any, options: .any).called(.never)
    }
}
#endif
