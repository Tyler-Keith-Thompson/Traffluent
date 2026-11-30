#if canImport(AppKit) && !targetEnvironment(macCatalyst)
public import AppKit
import AppKitTracking
import Events
import Trackers

extension NSApplication {
    /// Tracks ``DeepLinkOpened`` for each of `urls` through the application delegate's tracker:
    /// each link's scheme, host and path, never its query or fragment; a file URL tracks nothing.
    ///
    /// Nothing is tracked unless the app calls it. Forward the application delegate's
    /// `application(_:open:)` to it:
    ///
    /// ```swift
    /// func application(_ application: NSApplication, open urls: [URL]) {
    ///     application.trackDeepLinks(urls)
    /// }
    /// ```
    ///
    /// Each link tracks once, in the order of `urls`. The tracker is the application delegate's,
    /// when it is a `TrackerProviding` (module `AppKitTracking`), and otherwise the one a view
    /// whose tracker was never set gets: the bootstrapped tracker (`Tracker.bootstrap(_:)`), or
    /// none, dropping the event with a warning. The record's call site is where this is called.
    ///
    /// In an app with SwiftUI's lifecycle, the application delegate is SwiftUI's own object, even
    /// with an `@NSApplicationDelegateAdaptor`, so the adaptor's delegate isn't asked for a
    /// tracker, though it is a `TrackerProviding`. Such an app gives its scene's root view
    /// `trackDeepLinks(kinds:_:)` instead.
    ///
    /// - Parameters:
    ///   - urls: The links the app was opened with.
    ///   - file: The caller's file; leave it to its default.
    ///   - fileID: The caller's module and file name; leave it to its default.
    ///   - function: The caller's enclosing declaration; leave it to its default.
    ///   - line: The caller's line; leave it to its default.
    ///   - column: The caller's column; leave it to its default.
    ///   - deepLinkOpened: The event to track for each link, or `nil` to skip it; a
    ///     ``DeepLinkOpened`` of the link by default. A link for which it throws, such as a file
    ///     URL given to `DeepLinkOpened(url:)`, is skipped.
    public func trackDeepLinks(
        _ urls: [URL],
        file: String = #file,
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line,
        column: Int = #column,
        _ deepLinkOpened: (URL) throws -> DeepLinkOpened? = { try DeepLinkOpened(url: $0) }
    ) {
        let tracker = deepLinkTracker
        let callSite = SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column)
        for url in urls {
            tracker.trackDeepLink(url, at: callSite, deepLinkOpened)
        }
    }

    /// Tracks ``DeepLinkOpened`` for the universal link `userActivity` continues, through the
    /// application delegate's tracker; nothing for any other activity.
    ///
    /// Call it from the application delegate's
    /// `application(_:continue:restorationHandler:)`. A universal link is a browsing-web activity
    /// (`NSUserActivityTypeBrowsingWeb`), and its `webpageURL` is the link. Any other activity,
    /// such as Handoff's, or one without a web page, tracks nothing. The tracker and the call site
    /// are those `trackDeepLinks(_:)` uses.
    ///
    /// - Parameters:
    ///   - userActivity: The activity the app continues.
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
}

extension NSApplication {
    /// The tracker the app's links go through: its delegate's, else the one a view whose tracker
    /// was never set gets.
    fileprivate var deepLinkTracker: Tracker {
        (delegate as? TrackerProviding)?.tracker ?? .viewDefault
    }
}
#endif
