// UIKit's scenes are on iOS, which these tests run on, in the simulator's test host
// (SIMULATOR_TESTS in scripts/modules.py); elsewhere they build empty. Each test sets the tracker
// of the test host's one window scene and removes it before it awaits, so the suite runs
// serialized.
//
// `UIOpenURLContext` and `UIScene.ConnectionOptions` have no public initializer, so the spellings
// that take them, which only map them to URLs, are reached by no test; the URL and activity
// spellings they share their tracking with are.
#if canImport(UIKit) && !os(watchOS)
import DeepLinkTracking
import Events
import Testing
import Trackers
import UIKit
import UIKitTracking

@MainActor
@Suite("UIScene.trackDeepLink", .serialized, .timeLimit(.minutes(1)))
struct UISceneDeepLinkTests {
    @Test("A link tracks DeepLinkOpened through the scene's tracker, without its query or fragment")
    func link() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let url = try #require(URL(string: "myapp://shop/item/42?token=x#frag"))
        let expected = [try DeepLinkOpened(url: try #require(URL(string: "myapp://shop/item/42")))]

        windowScene.traitOverrides.tracker = tracker
        windowScene.trackDeepLink(url)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    @Test("The record's call site is where trackDeepLink is called")
    func callSite() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let url = try #require(URL(string: "myapp://shop"))
        let expectedLine = #line + 4
        let expected: [Int?] = [expectedLine]

        windowScene.traitOverrides.tracker = tracker
        windowScene.trackDeepLink(url)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [Int?] = []
        for await record in tracker.records {
            actual.append(record.sourceLocation?.line)
        }
        #expect(actual == expected)
    }

    @Test("A universal link's activity tracks its web page; Handoff's, and a browsing-web activity without a page, track nothing")
    func userActivities() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let universalLink = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        universalLink.webpageURL = URL(string: "https://example.com/products/tote?utm_campaign=fall#reviews")
        let handoff = NSUserActivity(activityType: "com.example.store.viewing-product")
        handoff.webpageURL = URL(string: "https://example.com/handoff")
        let withoutPage = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        let expected = [try DeepLinkOpened(url: try #require(URL(string: "https://example.com/products/tote")))]

        windowScene.traitOverrides.tracker = tracker
        windowScene.trackDeepLink(handoff)
        windowScene.trackDeepLink(withoutPage)
        windowScene.trackDeepLink(universalLink)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    @Test("A closure returning nil turns deep link tracking off for that link, and one it renames tracks the renamed event")
    func closure() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let debug = try #require(URL(string: "myapp://debug/menu"))
        let item = try #require(URL(string: "myapp://shop/item/42"))
        var renamed = try DeepLinkOpened(url: item)
        renamed.path = "/item/:id"
        let expected = [renamed]
        func deepLinkOpened(_ url: URL) throws(NotADeepLink) -> DeepLinkOpened? {
            guard url.host() != "debug" else { return nil }
            var opened = try DeepLinkOpened(url: url)
            opened.path = "/item/:id"
            return opened
        }

        windowScene.traitOverrides.tracker = tracker
        windowScene.trackDeepLink(debug, deepLinkOpened)
        windowScene.trackDeepLink(item, deepLinkOpened)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    @Test("A file the scene is handed (Open in, the share sheet), a file URL, tracks nothing, by default and through a closure calling DeepLinkOpened(url:); the link beside it tracks")
    func fileURL() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let document = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/Documents/Inbox/Medical Report.pdf")
        let item = try #require(URL(string: "myapp://shop/item/42"))
        var renamed = try DeepLinkOpened(url: item)
        renamed.path = "/item/:id"
        let expected = [try DeepLinkOpened(url: item), renamed]
        func deepLinkOpened(_ url: URL) throws(NotADeepLink) -> DeepLinkOpened? {
            var opened = try DeepLinkOpened(url: url)
            opened.path = "/item/:id"
            return opened
        }

        windowScene.traitOverrides.tracker = tracker
        windowScene.trackDeepLink(document)
        windowScene.trackDeepLink(item)
        windowScene.trackDeepLink(document, deepLinkOpened)
        windowScene.trackDeepLink(item, deepLinkOpened)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }

    // Opt in means the library never watches the scene's callbacks: setting the scene's tracker
    // doesn't make a scene delegate's links tracked. A delegate that handles a link itself and
    // doesn't forward it tracks nothing; one that forwards the same link to the scene tracks it.
    final class RoutingSceneDelegate: NSObject, UIWindowSceneDelegate {
        var routed: [URL] = []

        func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
            if let url = userActivity.webpageURL {
                routed.append(url)
            }
        }
    }

    final class ForwardingSceneDelegate: NSObject, UIWindowSceneDelegate {
        func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
            scene.trackDeepLink(userActivity)
        }
    }

    @Test("Deep link tracking is opt in: a scene with a tracker whose delegate handles a universal link without forwarding it tracks nothing, and one forwarding the same link tracks it")
    func optIn() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let universalLink = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        let link = try #require(URL(string: "https://example.com/products/tote"))
        universalLink.webpageURL = link
        let routing = RoutingSceneDelegate()
        let forwarding = ForwardingSceneDelegate()
        let expectedRouted = [link]
        let expected = [try DeepLinkOpened(url: link)]

        windowScene.traitOverrides.tracker = tracker
        routing.scene(windowScene, continue: universalLink)
        // The tracker sees nothing from the routing delegate: had it tracked, its record would
        // come first.
        forwarding.scene(windowScene, continue: universalLink)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        let actualRouted = routing.routed
        #expect(actualRouted == expectedRouted)
        #expect(actual == expected)
    }
}
#endif
