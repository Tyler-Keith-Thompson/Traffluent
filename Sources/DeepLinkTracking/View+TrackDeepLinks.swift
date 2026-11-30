#if canImport(SwiftUI)
import Events
public import Foundation
public import SwiftUI
import SwiftUITracking
import Trackers

extension View {
    /// Tracks ``DeepLinkOpened`` through the environment's tracker each time the scene this view
    /// is in is opened with a link: its scheme, host and path, never its query or fragment.
    ///
    /// Nothing is tracked until a view applies it. Apply it once, at the root of each scene's
    /// views, inside the tracker:
    ///
    /// ```swift
    /// WindowGroup {
    ///     ContentView()
    ///         .trackDeepLinks()
    ///         .tracker(tracker)
    /// }
    /// ```
    ///
    /// It tracks through the tracker its environment holds, so `.tracker(_:)` goes after it,
    /// outside; applied the other way round, `.tracker(_:)` sets the tracker only for the views
    /// inside, and the modifier gets the one a view whose tracker was never set gets.
    ///
    /// SwiftUI calls every `onOpenURL(perform:)` handler in the scene's views with each link,
    /// wherever they are and in no set order, so the app's own handlers still run and this one
    /// runs beside them, whichever views they are on. A second `trackDeepLinks` in the same
    /// scene tracks each link twice. Views in a window SwiftUI doesn't manage, such as a
    /// `UIHostingController` the app shows in a `UIWindow` of its own, get no links. A file the
    /// system hands the app (from "Open in…" or the share sheet) arrives as a file URL, which
    /// tracks nothing.
    ///
    /// SwiftUI passes a universal link to `onOpenURL(perform:)` as a URL, so `.openURL`, the
    /// default, tracks both a link of the app's own scheme and a universal link. Add
    /// ``DeepLinkOpened/Kind/browsingWeb`` only where the app already takes its universal links
    /// through `onContinueUserActivity(NSUserActivityTypeBrowsingWeb)`: the modifier then
    /// registers a handler of its own for that activity, which runs beside the app's, and tracks
    /// the activity's `webpageURL`. Once a scene has such a handler, SwiftUI hands it universal
    /// links as activities, no longer as URLs to `onOpenURL(perform:)`, so in an app that takes
    /// them through `onOpenURL` it would stop them reaching the app's own handler. An empty set
    /// turns deep link tracking off without removing the modifier, and changing the kinds keeps
    /// the views' identity and state.
    ///
    /// `deepLinkOpened` makes the event from each link, so an app can rename a path, such as
    /// `/item/42` to `/item/:id`, or return `nil` to skip a link. Rename or skip every route that
    /// carries a secret in its path, such as a sign-in, password reset or invitation link
    /// (`https://example.com/reset/9f8a…`), as the path is otherwise tracked as the link has it:
    ///
    /// ```swift
    /// .trackDeepLinks { url in
    ///     var opened = try DeepLinkOpened(url: url)
    ///     if opened.path.hasPrefix("/reset/") { opened.path = "/reset/:token" }
    ///     return opened
    /// }
    /// ```
    ///
    /// Each open goes through the tracker the view's environment holds as the link arrives. The
    /// record's call site is where the modifier is applied.
    ///
    /// - Parameters:
    ///   - kinds: The ways SwiftUI hands over a link to track; `onOpenURL(perform:)` alone by
    ///     default.
    ///   - file: The caller's file; leave it to its default.
    ///   - fileID: The caller's module and file name; leave it to its default.
    ///   - function: The caller's enclosing declaration; leave it to its default.
    ///   - line: The caller's line; leave it to its default.
    ///   - column: The caller's column; leave it to its default.
    ///   - deepLinkOpened: The event to track for a link, or `nil` to skip it; a
    ///     ``DeepLinkOpened`` of the link by default. A link for which it throws, such as a file
    ///     URL given to `DeepLinkOpened(url:)`, is skipped. It runs on the main actor as the link
    ///     arrives, so keep it fast.
    /// - Returns: The view, tracking the links its scene is opened with.
    public func trackDeepLinks(
        kinds: Set<DeepLinkOpened.Kind> = [.openURL],
        file: String = #file,
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line,
        column: Int = #column,
        _ deepLinkOpened: @escaping @MainActor (URL) throws -> DeepLinkOpened? = { try DeepLinkOpened(url: $0) }
    ) -> some View {
        modifier(TrackDeepLinks(
            kinds: kinds,
            callSite: SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column),
            deepLinkOpened: deepLinkOpened
        ))
    }
}

/// Tracks each link its content's scene is opened with, of the kinds it listens to.
// `.openURL` alone by default: registering a browsing-web activity handler is a change to how
// SwiftUI hands the app its universal links, which an app that takes them through `onOpenURL`
// shouldn't get from a tracking modifier. One that takes them as an activity already has such a
// handler, and says so with `.browsingWeb`.
//
// Both handlers are always attached, and the kinds are checked inside them or in the activity
// type, rather than attaching a handler only while its kind is on: a view that adds a modifier in
// one branch of an `if` and not in the other is two views, so switching the kinds at run time
// would replace the whole subtree under the scene's root, dropping its `@State` and running its
// `onAppear` and `trackScreen` again. With `.browsingWeb` off, the activity handler waits for a
// type no activity has, so it never runs and SwiftUI still hands universal links to `onOpenURL`.
struct TrackDeepLinks: ViewModifier {
    let kinds: Set<DeepLinkOpened.Kind>
    let callSite: SourceLocation
    let deepLinkOpened: @MainActor (URL) throws -> DeepLinkOpened?
    @Environment(\.tracker) private var tracker

    func body(content: Content) -> some View {
        content
            .onOpenURL { [kinds, tracker, callSite, deepLinkOpened] url in
                guard kinds.contains(.openURL) else { return }
                tracker.trackDeepLink(url, at: callSite, deepLinkOpened)
            }
            .onContinueUserActivity(kinds.browsingWebActivityType) { [tracker, callSite, deepLinkOpened] activity in
                guard let url = activity.deepLinkURL else { return }
                tracker.trackDeepLink(url, at: callSite, deepLinkOpened)
            }
    }
}

extension Set<DeepLinkOpened.Kind> {
    /// The activity type the modifier's activity handler waits for: a browsing-web activity's
    /// when `.browsingWeb` is on, and otherwise one no activity has.
    fileprivate var browsingWebActivityType: String {
        contains(.browsingWeb) ? NSUserActivityTypeBrowsingWeb : "traffluent.deep-link-tracking.off"
    }
}
#endif
