#if canImport(PostHog)
public import Destinations
public import Events
import Foundation
import JSONValues
import Logging
import PropertyJSON
public import TrackingPlans

/// A destination that hands each record to PostHog's own SDK, posthog-ios, as one `capture` call.
///
/// Set the SDK up opted out, so it collects nothing before the user decides, and deliver to this
/// destination as to any other:
///
/// ```swift
/// let config = PostHogConfig(projectToken: projectToken, host: "https://eu.i.posthog.com")
/// config.optOut = true
/// PostHogSDK.shared.setup(config)
///
/// let postHog = PostHogDestination(plan: try TrackingPlan())
/// let delivery = tracker.records.batch().deliver(to: postHog.accepting(.analytics))
/// ```
///
/// A batch reaches a destination only once its events' consent categories are granted, so the
/// first batch opts the SDK in. The SDK can't learn of a later withdrawal from the tracker: call
/// `PostHogSDK.shared.optOut()` where the app calls `Consent.deny(_:)`.
///
/// Each record is captured under its session (the record's own identifier when it has none) as
/// `distinctId` and `$session_id`, at the time it was tracked, with its properties read through
/// `plan`. A `Sensitive` value is never sent. Every event is anonymous: PostHog makes no person
/// profile and adds no location from the request's address. A record whose event `plan` doesn't
/// describe is left out and logged. The SDK uploads what it has captured on its own timer, and
/// once more when the delivery finishes, so the last batch of a finished tracker is sent without
/// waiting for that timer.
public struct PostHogDestination: Destination {
    private let postHog: any PostHogClient
    private let reader: PropertyReader

    private static let logger = Logger(label: "PostHogSDKDestination.PostHogDestination")

    /// A destination capturing through the SDK's shared instance, `PostHogSDK.shared`.
    ///
    /// - Parameter plan: The tracking plan of every event the destination is given.
    public init(plan: TrackingPlan) {
        self.init(postHog: _PostHogClient(), plan: plan)
    }

    /// A destination capturing through `postHog`.
    ///
    /// - Parameters:
    ///   - postHog: The SDK's calls.
    ///   - plan: The tracking plan of every event the destination is given.
    public init(postHog: any PostHogClient, plan: TrackingPlan) {
        self.postHog = postHog
        reader = PropertyReader(plan: plan)
    }

    /// Captures each record of `batch`, which the SDK queues on disk for its next upload.
    ///
    /// - Parameter batch: Records of tracked events, oldest first.
    public func receive(_ batch: [EventRecord]) async {
        if postHog.isOptOut() {
            postHog.optIn()
        }
        for record in batch {
            let properties: [String: JSON]
            do {
                properties = try reader.properties(of: record, includingSensitiveValues: false)
            } catch {
                Self.logger.error("Left a record of \(record.name) out: \(error)")
                continue
            }
            let identity = record.pseudonymousIdentity
            var captured = properties.mapValues(\.postHogValue)
            if case .session(let session) = identity {
                captured["$session_id"] = session.uuidString.lowercased()
            }
            captured["$geoip_disable"] = true
            postHog.capture(
                record.name,
                distinctId: identity.uuid.uuidString.lowercased(),
                properties: captured,
                timestamp: record.timestamp,
                options: ["process_person_profile": false])
        }
    }

    /// Uploads everything the SDK has queued, once the delivery has handed over its last batch.
    public func finish() async {
        postHog.flush()
    }
}

extension JSON {
    /// The value as the SDK's `[String: Any]` properties hold it.
    fileprivate var postHogValue: Any {
        switch self {
        case .null: NSNull()
        case .string(let string): string
        case .integer(let integer): integer
        case .number(let number): number
        case .boolean(let boolean): boolean
        case .array(let elements): elements.map(\.postHogValue)
        case .object(let members): members.mapValues(\.postHogValue)
        }
    }
}
#endif
