import Events
import Foundation
import Trackers

extension Tracker {
    /// Tracks the event `deepLinkOpened` makes from `url`, as if `track` were called at
    /// `callSite`; nothing when it makes none, or throws because `url` is no deep link.
    func trackDeepLink(_ url: URL, at callSite: SourceLocation, _ deepLinkOpened: (URL) throws -> DeepLinkOpened?) {
        // Whatever the closure throws skips the link, as a nil would: `DeepLinkOpened(url:)`'s
        // NotADeepLink for a file URL, a document the app was asked to open, is no failure. The
        // closure throws untyped: a closure of several statements infers `any Error`, so a typed
        // throws would make every such closure name its error.
        guard let event = try? deepLinkOpened(url) else { return }
        track(event, file: callSite.file, fileID: callSite.fileID, function: callSite.function, line: callSite.line, column: callSite.column)
    }
}

#if canImport(Darwin)
extension NSUserActivity {
    /// The link a universal link's activity opens the app with: its web page's URL when it is a
    /// browsing-web activity, and `nil` for any other activity, such as Handoff's.
    var deepLinkURL: URL? {
        activityType == NSUserActivityTypeBrowsingWeb ? webpageURL : nil
    }
}
#endif
