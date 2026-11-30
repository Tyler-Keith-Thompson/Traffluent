// The UIKit deep links example of the "Automatic Tracking" article (AutomaticTracking.md in the
// umbrella catalog), verbatim. AutomaticTrackingExamplesTests runs on the Mac and Linux, where
// UIKit isn't, so it runs here, in the simulator. An extension of the suite the other UIKit tests
// are in, so it runs serialized with them: they share the test host's one window scene.
#if canImport(UIKit) && !os(watchOS)
import DeepLinkTracking
import Testing
import Trackers
import UIKit
import UIKitTracking

extension UISceneDeepLinkTests {
    final class SceneDelegate: NSObject, UIWindowSceneDelegate {
        let tracker: Tracker

        init(tracker: Tracker) {
            self.tracker = tracker
        }

        func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
            guard let windowScene = scene as? UIWindowScene else { return }
            windowScene.traitOverrides.tracker = tracker
            windowScene.trackDeepLinks(connectionOptions)  // the link that opened the scene, if any
        }

        func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
            scene.trackDeepLinks(URLContexts)
        }

        func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
            scene.trackDeepLink(userActivity)  // a universal link; Handoff's activities track nothing
        }
    }

    @Test("Automatic tracking article example: deep links in UIKit")
    func articleExample() async throws {
        let tracker = Tracker()
        let windowScene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let sceneDelegate = SceneDelegate(tracker: tracker)
        let universalLink = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        universalLink.webpageURL = URL(string: "https://example.com/products/tote?utm_campaign=fall")
        let expected = [try DeepLinkOpened(url: try #require(URL(string: "https://example.com/products/tote")))]

        // What scene(_:willConnectTo:options:) sets; its options have no public initializer.
        windowScene.traitOverrides.tracker = sceneDelegate.tracker
        sceneDelegate.scene(windowScene, continue: universalLink)
        windowScene.traitOverrides.remove(TrackerTrait.self)
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual == expected)
    }
}
#endif
