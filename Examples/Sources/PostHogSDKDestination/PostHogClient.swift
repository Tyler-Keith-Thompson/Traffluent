#if canImport(PostHog)
public import Foundation
import Mockable
import PostHog

/// The calls ``PostHogDestination`` makes on PostHog's SDK, posthog-ios, each with the SDK's own
/// name and meaning.
@Mockable
public protocol PostHogClient: Sendable {
    /// Queues an event on disk for the SDK's next upload.
    ///
    /// - Parameters:
    ///   - event: The event's name.
    ///   - distinctId: Who the event is about.
    ///   - properties: The event's properties.
    ///   - timestamp: When the event happened.
    ///   - options: How PostHog processes the event, apart from its properties
    ///     (`process_person_profile`).
    func capture(_ event: String, distinctId: String, properties: [String: Any], timestamp: Date, options: [String: Any])
    /// Uploads every queued event now.
    func flush()
    /// Whether the SDK ignores captures.
    func isOptOut() -> Bool
    /// Makes the SDK take captures again.
    func optIn()
}

// The SDK's shared instance, the one an app sets up with `PostHogSDK.shared.setup(_:)`. Reached on
// each call rather than held, because `PostHogSDK` is a class the SDK doesn't mark `Sendable`
// (though it guards its own state with locks); a conformance on `PostHogSDK` itself would need an
// `@unchecked Sendable` this example can't prove.
struct _PostHogClient: PostHogClient {
    func capture(_ event: String, distinctId: String, properties: [String: Any], timestamp: Date, options: [String: Any]) {
        PostHogSDK.shared.capture(event, distinctId: distinctId, properties: properties, timestamp: timestamp, options: options)
    }

    func flush() {
        PostHogSDK.shared.flush()
    }

    func isOptOut() -> Bool {
        PostHogSDK.shared.isOptOut()
    }

    func optIn() {
        PostHogSDK.shared.optIn()
    }
}
#endif
