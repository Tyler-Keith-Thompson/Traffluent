#if canImport(UIKit) && !os(watchOS)
import Events
public import Foundation
import Trackers
public import UIKit
import UIKitTracking

extension UIScene {
    /// Tracks ``DeepLinkOpened`` for `url` through this scene's tracker: the link's scheme, host
    /// and path, never its query or fragment; a file URL tracks nothing.
    ///
    /// Use it for a link the app receives some other way than its scene delegate's callbacks; the
    /// other spellings forward those. Nothing is tracked unless the app calls one of them.
    ///
    /// The tracker is the one the scene's traits hold (`traitCollection.tracker`, set with
    /// `traitOverrides.tracker`) when the scene is a `UIWindowScene`, and otherwise the one a view
    /// whose tracker was never set gets. The record's call site is where this is called.
    ///
    /// An app without scenes gets its links in its application delegate's
    /// `application(_:open:options:)`, and a `UIApplication` has no traits to hold a tracker, so
    /// this module has no call for it. Such an app tracks the event on its own tracker:
    /// `if let opened = try? DeepLinkOpened(url: url) { tracker.track(opened) }`.
    ///
    /// - Parameters:
    ///   - url: The link the scene was opened with.
    ///   - file: The caller's file; leave it to its default.
    ///   - fileID: The caller's module and file name; leave it to its default.
    ///   - function: The caller's enclosing declaration; leave it to its default.
    ///   - line: The caller's line; leave it to its default.
    ///   - column: The caller's column; leave it to its default.
    ///   - deepLinkOpened: The event to track for the link, or `nil` to skip it; a
    ///     ``DeepLinkOpened`` of the link by default. A link for which it throws, such as a file
    ///     URL given to `DeepLinkOpened(url:)`, is skipped.
    public func trackDeepLink(
        _ url: URL,
        file: String = #file,
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line,
        column: Int = #column,
        _ deepLinkOpened: (URL) throws -> DeepLinkOpened? = { try DeepLinkOpened(url: $0) }
    ) {
        deepLinkTracker.trackDeepLink(url, at: SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column), deepLinkOpened)
    }

    /// Tracks ``DeepLinkOpened`` for the universal link `userActivity` continues, through this
    /// scene's tracker; nothing for any other activity.
    ///
    /// Forward the scene delegate's `scene(_:continue:)` to it:
    ///
    /// ```swift
    /// func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    ///     scene.trackDeepLink(userActivity)
    /// }
    /// ```
    ///
    /// A universal link is a browsing-web activity (`NSUserActivityTypeBrowsingWeb`), and its
    /// `webpageURL` is the link. Any other activity, such as Handoff's, or one without a web page,
    /// tracks nothing. The tracker and the call site are those `trackDeepLink(_:)` for a URL
    /// uses.
    ///
    /// - Parameters:
    ///   - userActivity: The activity the scene continues.
    ///   - file: The caller's file; leave it to its default.
    ///   - fileID: The caller's module and file name; leave it to its default.
    ///   - function: The caller's enclosing declaration; leave it to its default.
    ///   - line: The caller's line; leave it to its default.
    ///   - column: The caller's column; leave it to its default.
    ///   - deepLinkOpened: The event to track for the link, or `nil` to skip it; a
    ///     ``DeepLinkOpened`` of the link by default. A link for which it throws, such as a file
    ///     URL given to `DeepLinkOpened(url:)`, is skipped.
    public func trackDeepLink(
        _ userActivity: NSUserActivity,
        file: String = #file,
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line,
        column: Int = #column,
        _ deepLinkOpened: (URL) throws -> DeepLinkOpened? = { try DeepLinkOpened(url: $0) }
    ) {
        guard let url = userActivity.deepLinkURL else { return }
        deepLinkTracker.trackDeepLink(url, at: SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column), deepLinkOpened)
    }

    /// Tracks ``DeepLinkOpened`` for each link of `urlContexts`, through this scene's tracker.
    ///
    /// Forward the scene delegate's `scene(_:openURLContexts:)` to it:
    ///
    /// ```swift
    /// func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    ///     scene.trackDeepLinks(URLContexts)
    /// }
    /// ```
    ///
    /// Each link tracks once, in the order of their URLs' text, as the set has none of its own.
    /// The tracker and the call site are those `trackDeepLink(_:)` for a URL uses.
    ///
    /// - Parameters:
    ///   - urlContexts: The links the scene was opened with.
    ///   - file: The caller's file; leave it to its default.
    ///   - fileID: The caller's module and file name; leave it to its default.
    ///   - function: The caller's enclosing declaration; leave it to its default.
    ///   - line: The caller's line; leave it to its default.
    ///   - column: The caller's column; leave it to its default.
    ///   - deepLinkOpened: The event to track for each link, or `nil` to skip it; a
    ///     ``DeepLinkOpened`` of the link by default. A link for which it throws, such as a file
    ///     URL given to `DeepLinkOpened(url:)`, is skipped.
    public func trackDeepLinks(
        _ urlContexts: Set<UIOpenURLContext>,
        file: String = #file,
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line,
        column: Int = #column,
        _ deepLinkOpened: (URL) throws -> DeepLinkOpened? = { try DeepLinkOpened(url: $0) }
    ) {
        trackDeepLinks(urlContexts.map(\.url), at: SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column), deepLinkOpened)
    }

    /// Tracks ``DeepLinkOpened`` for each link the scene connects with, through this scene's
    /// tracker: those of `connectionOptions`' URL contexts and of its universal links' activities.
    ///
    /// A link that launches the app, or opens a new scene, comes in the options the scene
    /// connects with rather than through `scene(_:openURLContexts:)` or `scene(_:continue:)`.
    /// Call it from the scene delegate's `scene(_:willConnectTo:options:)`, once the scene's
    /// tracker is set:
    ///
    /// ```swift
    /// windowScene.traitOverrides.tracker = tracker
    /// windowScene.trackDeepLinks(connectionOptions)
    /// ```
    ///
    /// Each link tracks once, in the order of their URLs' text. Activities other than a universal
    /// link's, such as Handoff's, track nothing. The tracker and the call site are those
    /// `trackDeepLink(_:)` for a URL uses.
    ///
    /// - Parameters:
    ///   - connectionOptions: The options the scene connects with.
    ///   - file: The caller's file; leave it to its default.
    ///   - fileID: The caller's module and file name; leave it to its default.
    ///   - function: The caller's enclosing declaration; leave it to its default.
    ///   - line: The caller's line; leave it to its default.
    ///   - column: The caller's column; leave it to its default.
    ///   - deepLinkOpened: The event to track for each link, or `nil` to skip it; a
    ///     ``DeepLinkOpened`` of the link by default. A link for which it throws, such as a file
    ///     URL given to `DeepLinkOpened(url:)`, is skipped.
    public func trackDeepLinks(
        _ connectionOptions: UIScene.ConnectionOptions,
        file: String = #file,
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line,
        column: Int = #column,
        _ deepLinkOpened: (URL) throws -> DeepLinkOpened? = { try DeepLinkOpened(url: $0) }
    ) {
        let urls = connectionOptions.urlContexts.map(\.url) + connectionOptions.userActivities.compactMap(\.deepLinkURL)
        trackDeepLinks(urls, at: SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column), deepLinkOpened)
    }
}

extension UIScene {
    /// The tracker this scene's links go through: its traits' when it is a window scene, else
    /// the one a view whose tracker was never set gets.
    fileprivate var deepLinkTracker: Tracker {
        (self as? UIWindowScene)?.traitCollection.tracker ?? .viewDefault
    }

    /// Tracks each of `urls` once, ordered by their text, as a set of contexts has no order.
    fileprivate func trackDeepLinks(_ urls: [URL], at callSite: SourceLocation, _ deepLinkOpened: (URL) throws -> DeepLinkOpened?) {
        let tracker = deepLinkTracker
        for url in urls.sorted(by: { $0.absoluteString < $1.absoluteString }) {
            tracker.trackDeepLink(url, at: callSite, deepLinkOpened)
        }
    }
}
#endif
