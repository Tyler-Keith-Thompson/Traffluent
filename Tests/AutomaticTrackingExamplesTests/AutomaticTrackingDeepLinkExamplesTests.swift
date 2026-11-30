// The SwiftUI and AppKit deep link examples of the "Automatic Tracking" article
// (Sources/Traffluent/Traffluent.docc/AutomaticTracking.md), verbatim. They need SwiftUI and
// AppKit, so they run on the Mac alone; the UIKit one runs in the simulator, in
// DeepLinkTrackingTests. The SwiftUI example's closure runs with real link opens in
// DeepLinkTrackingUITests, whose app holds it verbatim.
#if os(macOS)
import AppKit
import SwiftUI
import Testing
import Traffluent

@MainActor
@Suite("Automatic tracking examples: deep links", .serialized, .timeLimit(.minutes(1)))
struct AutomaticTrackingDeepLinkExamplesTests {
    struct ContentView: View {
        var body: some View {
            Text("Store")
        }
    }

    struct StoreRoot: View {
        let tracker: Tracker

        var body: some View {
            // The root of the WindowGroup's views, inside the tracker:
            ContentView()
                .trackDeepLinks { url in
                    guard url.host() != "debug" else { return nil }  // the debug menu's links aren't tracked
                    var opened = try DeepLinkOpened(url: url)
                    if opened.path.hasPrefix("/reset/") {
                        opened.path = "/reset/:token"  // a password reset link's token stays out of analytics
                    }
                    return opened
                }
                .tracker(tracker)
        }
    }

    final class AppDelegate: NSObject, NSApplicationDelegate, TrackerProviding {
        let tracker: Tracker

        init(tracker: Tracker) {
            self.tracker = tracker
        }

        func application(_ application: NSApplication, open urls: [URL]) {
            application.trackDeepLinks(urls)
        }
    }

    @Test("Deep links in SwiftUI: the modifier tracks nothing as its view appears, only links the scene is opened with")
    func swiftUI() async {
        let tracker = Tracker()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: StoreRoot(tracker: tracker))
        let expected = 0

        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await tracker.finish()

        var actual = 0
        for await _ in tracker.records {
            actual += 1
        }
        #expect(actual == expected)
    }

    @Test("Deep links in AppKit: the application delegate's links track DeepLinkOpened without their query")
    func appKit() async throws {
        let tracker = Tracker()
        let application = NSApplication.shared
        let delegate = AppDelegate(tracker: tracker)
        let url = try #require(URL(string: "myapp://Shop/item/42?token=x#reviews"))
        let expectedSchemes = ["myapp"]
        let expectedHosts: [String?] = ["shop"]
        let expectedPaths = ["/item/42"]

        // The application's delegate is the process's, so it is put back before the test awaits
        // and another test could run.
        let previous = application.delegate
        application.delegate = delegate
        delegate.application(application, open: [url])
        application.delegate = previous
        await tracker.finish()

        var actual: [DeepLinkOpened] = []
        for await record in tracker.records {
            actual.append(try #require(record.event as? DeepLinkOpened))
        }
        #expect(actual.map(\.scheme) == expectedSchemes)
        #expect(actual.map(\.host) == expectedHosts)
        #expect(actual.map(\.path) == expectedPaths)
    }
}
#endif
