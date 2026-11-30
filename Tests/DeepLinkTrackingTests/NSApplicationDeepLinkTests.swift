// AppKit is the Mac's alone; elsewhere these tests build empty.
#if os(macOS)
import AppKit
import AppKitTracking
import DeepLinkTracking
import Events
import Testing
import Trackers

@MainActor
@Suite("NSApplication.trackDeepLinks", .serialized, .timeLimit(.minutes(1)))
struct NSApplicationDeepLinkTests {
    final class TrackingDelegate: NSObject, NSApplicationDelegate, TrackerProviding {
        let tracker: Tracker

        init(tracker: Tracker) {
            self.tracker = tracker
        }
    }

    @Test("Each link tracks DeepLinkOpened through the application delegate's tracker, in the order given, without its query or fragment")
    func links() async throws {
        let tracker = Tracker()
        let application = NSApplication.shared
        let delegate = TrackingDelegate(tracker: tracker)
        let urls = [
            try #require(URL(string: "myapp://shop/item/42?token=x#frag")),
            try #require(URL(string: "https://example.com/products/tote?utm_campaign=fall")),
        ]
        let expected = [
            try DeepLinkOpened(url: try #require(URL(string: "myapp://shop/item/42"))),
            try DeepLinkOpened(url: try #require(URL(string: "https://example.com/products/tote"))),
        ]

        // The application's delegate is the process's, so it is put back before the test awaits
        // and another test could run.
        let previous = application.delegate
        application.delegate = delegate
        application.trackDeepLinks(urls)
        application.delegate = previous
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    @Test("Each record's call site is where trackDeepLinks is called")
    func callSite() async throws {
        let tracker = Tracker()
        let application = NSApplication.shared
        let delegate = TrackingDelegate(tracker: tracker)
        let url = try #require(URL(string: "myapp://shop"))
        let expectedLine = #line + 5
        let expected: [Int?] = [expectedLine]

        let previous = application.delegate
        application.delegate = delegate
        application.trackDeepLinks([url])
        application.delegate = previous
        await tracker.finish()

        var actual: [Int?] = []
        for await record in tracker.records {
            actual.append(record.sourceLocation?.line)
        }
        #expect(actual == expected)
    }

    @Test("A link the closure skips tracks nothing, and one it renames tracks the renamed event")
    func closure() async throws {
        let tracker = Tracker()
        let application = NSApplication.shared
        let delegate = TrackingDelegate(tracker: tracker)
        let urls = [
            try #require(URL(string: "myapp://debug/menu")),
            try #require(URL(string: "myapp://shop/item/42")),
        ]
        var renamed = try DeepLinkOpened(url: try #require(URL(string: "myapp://shop/item/42")))
        renamed.path = "/item/:id"
        let expected = [renamed]

        let previous = application.delegate
        application.delegate = delegate
        application.trackDeepLinks(urls) { url in
            guard url.host() != "debug" else { return nil }
            var opened = try DeepLinkOpened(url: url)
            opened.path = "/item/:id"
            return opened
        }
        application.delegate = previous
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    @Test("A document the Finder opens, a file URL, tracks nothing, by default and through a closure calling DeepLinkOpened(url:); the link beside it tracks")
    func fileURL() async throws {
        let tracker = Tracker()
        let application = NSApplication.shared
        let delegate = TrackingDelegate(tracker: tracker)
        let urls = [
            URL(fileURLWithPath: "/Users/ana/Documents/Medical Report.pdf"),
            try #require(URL(string: "myapp://shop/item/42")),
        ]
        var renamed = try DeepLinkOpened(url: try #require(URL(string: "myapp://shop/item/42")))
        renamed.path = "/item/:id"
        let expected = [try DeepLinkOpened(url: try #require(URL(string: "myapp://shop/item/42"))), renamed]

        let previous = application.delegate
        application.delegate = delegate
        application.trackDeepLinks(urls)
        application.trackDeepLinks(urls) { url in
            var opened = try DeepLinkOpened(url: url)
            opened.path = "/item/:id"
            return opened
        }
        application.delegate = previous
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    @Test("A universal link's activity tracks its web page; Handoff's, and a browsing-web activity without a page, track nothing")
    func userActivities() async throws {
        let tracker = Tracker()
        let application = NSApplication.shared
        let delegate = TrackingDelegate(tracker: tracker)
        let universalLink = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        universalLink.webpageURL = URL(string: "https://example.com/products/tote?utm_campaign=fall#reviews")
        let handoff = NSUserActivity(activityType: "com.example.store.viewing-product")
        handoff.webpageURL = URL(string: "https://example.com/handoff")
        let withoutPage = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        let expected = [try DeepLinkOpened(url: try #require(URL(string: "https://example.com/products/tote")))]

        let previous = application.delegate
        application.delegate = delegate
        application.trackDeepLink(handoff)
        application.trackDeepLink(withoutPage)
        application.trackDeepLink(universalLink)
        application.delegate = previous
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }
}
#endif
