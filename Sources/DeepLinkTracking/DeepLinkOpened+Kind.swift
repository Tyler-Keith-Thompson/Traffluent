#if canImport(SwiftUI)
extension DeepLinkOpened {
    /// A way SwiftUI hands a scene the link it was opened with: pass the ones to track as
    /// `trackDeepLinks`'s `kinds`.
    // Not CaseIterable, unlike the other modules' kinds: turning on every kind would register a
    // browsing-web activity handler, which changes how SwiftUI routes the app's universal links,
    // so an app names `.browsingWeb` itself.
    public enum Kind: Hashable, Sendable {
        /// `onOpenURL(perform:)`: a link of the app's own URL scheme, and a universal link, which
        /// SwiftUI passes as a URL.
        case openURL

        /// `onContinueUserActivity(_:perform:)` for `NSUserActivityTypeBrowsingWeb`: a universal
        /// link, where the app takes those as a user activity.
        ///
        /// Turning it on registers a browsing-web activity handler, and once a scene has one,
        /// SwiftUI hands it universal links as activities, no longer as URLs to
        /// `onOpenURL(perform:)`. Turn it on only in an app that already takes its universal links
        /// through `onContinueUserActivity(NSUserActivityTypeBrowsingWeb)`.
        case browsingWeb
    }
}
#endif
