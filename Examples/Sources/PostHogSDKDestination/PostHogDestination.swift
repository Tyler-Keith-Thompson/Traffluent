#if canImport(PostHog)
public import Destinations
public import Events
import Foundation
import JSONValues
import Logging
import PropertyJSON
import Synchronization
public import Trackers
public import TrackingPlans

/// A destination that hands each record to PostHog's own SDK, posthog-ios, as one `capture` call.
///
/// Set the SDK up opted out, so it collects nothing before the user decides, give the destination
/// the tracker's consent and the category it serves, have it follow that category, and deliver to
/// it as to any other destination:
///
/// ```swift
/// let config = PostHogConfig(projectToken: projectToken, host: "https://eu.i.posthog.com")
/// config.optOut = true
/// PostHogSDK.shared.setup(config)
///
/// let postHog = PostHogDestination(plan: try TrackingPlan(), consent: consent, category: .analytics)
/// Task { await postHog.followConsent() }
/// let delivery = tracker.records.batch().deliver(to: postHog.accepting(.analytics))
/// ```
///
/// The SDK takes captures only while the category is granted: the destination opts it in or out
/// for the category's status as it is made and again as each batch arrives, so records released
/// by a grant are captured even before ``followConsent()`` has seen it. ``followConsent()`` opts the
/// SDK out when the user withdraws consent and in again when they grant it, until every tracker
/// given the consent has finished; it follows the tracker running when it starts, so start it
/// again for each tracker made later. A batch of records let through before a withdrawal can still
/// arrive after it; the SDK, opted out by then, ignores it.
///
/// Make one destination per SDK instance: the SDK has one opt-in for everything it captures, so
/// two destinations over `PostHogSDK.shared` with different categories opt it in and out over each
/// other. Narrow the destination to its own category with `accepting(_:)`, as above, so the
/// records it captures are the ones whose consent it follows.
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
    private let consent: Consent
    private let category: ConsentCategory
    private let optInLock = OptInLock()

    private static let logger = Logger(label: "PostHogSDKDestination.PostHogDestination")

    /// A destination capturing through the SDK's shared instance, `PostHogSDK.shared`, which it
    /// opts in or out for `category`'s status in `consent` now.
    ///
    /// - Parameters:
    ///   - plan: The tracking plan of every event the destination is given.
    ///   - consent: The consent of the tracker whose records the destination is given.
    ///   - category: The consent category the SDK collects for.
    public init(plan: TrackingPlan, consent: Consent, category: ConsentCategory) {
        self.init(postHog: _PostHogClient(), plan: plan, consent: consent, category: category)
    }

    /// A destination capturing through `postHog`, which it opts in or out for `category`'s status
    /// in `consent` now.
    ///
    /// - Parameters:
    ///   - postHog: The SDK's calls.
    ///   - plan: The tracking plan of every event the destination is given.
    ///   - consent: The consent of the tracker whose records the destination is given.
    ///   - category: The consent category the SDK collects for.
    public init(postHog: any PostHogClient, plan: TrackingPlan, consent: Consent, category: ConsentCategory) {
        self.postHog = postHog
        reader = PropertyReader(plan: plan)
        self.consent = consent
        self.category = category
        // Here rather than only in followConsent(), whose task may start after the first batch
        // arrives: the SDK is opted in before any batch can reach the destination.
        applyCurrentStatus()
    }

    /// Opts the SDK in each time the category is granted and out each time it is denied, until
    /// every tracker given the consent has finished.
    ///
    /// Run it in a task of its own for as long as the app tracks. It ends when the consent's last
    /// tracker finishes; a tracker made after that needs it started again.
    public func followConsent() async {
        for await status in consent.statuses(of: category) {
            optInLock.mutex.withLock { _ in postHog.apply(status) }
        }
    }

    /// Captures each record of `batch`, which the SDK queues on disk for its next upload.
    ///
    /// - Parameter batch: Records of tracked events, oldest first.
    public func receive(_ batch: [EventRecord]) async {
        // A grant releases held records at once, so a batch can arrive before followConsent()'s
        // task has opted the SDK in, which would discard the captures silently.
        applyCurrentStatus()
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

extension PostHogDestination {
    /// Opts the SDK in or out for the category's status now.
    ///
    /// Reading the status and applying it under the lock followConsent() applies under keeps a
    /// stale read here from landing after a withdrawal: were a denial to come between this read
    /// and its opt-in, followConsent()'s opt-out would wait for the opt-in, then undo it.
    fileprivate func applyCurrentStatus() {
        optInLock.mutex.withLock { _ in postHog.apply(consent.status(of: category)) }
    }

    /// The lock around opting the SDK in or out, shared by a destination's copies: a class, since
    /// a `Mutex` can't be copied. A `Mutex` rather than an actor, as `init` applies the status
    /// synchronously and the SDK's calls are quick and don't suspend.
    fileprivate final class OptInLock: Sendable {
        let mutex = Mutex(())
    }
}

extension PostHogClient {
    /// Opts the SDK in for a granted category, and out for any other.
    fileprivate func apply(_ status: ConsentStatus) {
        switch status {
        case .granted: optIn()
        case .denied, .undecided: optOut()
        }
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
