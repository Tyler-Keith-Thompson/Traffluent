// The app the UI tests open links in (XCUIDevice's system.open(_:)): a SwiftUI app whose URL
// scheme is "traffluentdeeplinks", with `trackDeepLinks` at the root of its scene's views and an
// `onOpenURL` of its own on the view inside. It shows what its tracker publishes in the label
// "log", one "scheme host path" entry per record ("-" for a nil host or an empty path), joined by
// " | ", and the links its own handler got in the label "opened".
//
// Launch arguments set it up: `-closure default` (the modifier's default closure, the default) or
// `article` (the Automatic Tracking article's SwiftUI example, which skips "debug" links and
// renames "/reset/" paths). The button "Sentinel" tracks "traffluentdeeplinks sentinel" by hand.
// The button "Toggle tracking" switches the modifier's kinds between `[.openURL]` and `[]`, and
// "Count" counts taps in the view under the modifier, whose count and number of appearances show
// whether the switch kept that view's identity.
import DeepLinkTracking
import Events
import SwiftUI
import SwiftUITracking
import Trackers

@main
struct DeepLinkApp: App {
    @State private var model = Model()

    var body: some Scene {
        WindowGroup {
            Root(model: model)
        }
    }
}

/// What the app shows: its tracker's records, the links its own handler got, and the view under the
/// modifier's taps and appearances.
@MainActor
@Observable
final class Model {
    let tracker = Tracker()
    var log: [String] = []
    var opened: [String] = []
    var appearances = 0
    var callSite = "(none)"

    /// The line `trackDeepLinks` is applied on, with the default closure.
    static var callSiteLine = 0

    init() {
        Task { [tracker] in
            for await record in tracker.records {
                guard let opened = record.event as? DeepLinkOpened else { continue }
                log.append("\(opened.scheme) \(opened.host ?? "-") \(opened.path.isEmpty ? "-" : opened.path)")
                let site = record.sourceLocation
                callSite = site?.fileID == #fileID && site?.line == Model.callSiteLine ? "call site matches" : "call site \(site?.fileID ?? "-"):\(site?.line ?? 0)"
            }
        }
    }
}

struct Root: View {
    let model: Model
    @State private var isTracking = true

    var body: some View {
        let kinds: Set<DeepLinkOpened.Kind> = isTracking ? [.openURL] : []
        let content = ContentView(model: model, isTracking: $isTracking)
        // The tracker outside the modifier, so the modifier's environment holds it.
        switch UserDefaults.standard.string(forKey: "closure") {
        case "article":
            // The Automatic Tracking article's deep links example's closure, verbatim from here.
            content
                .trackDeepLinks(kinds: kinds) { url in
                    guard url.host() != "debug" else { return nil }  // the debug menu's links aren't tracked
                    var opened = try DeepLinkOpened(url: url)
                    if opened.path.hasPrefix("/reset/") {
                        opened.path = "/reset/:token"  // a password reset link's token stays out of analytics
                    }
                    return opened
                }
                .tracker(model.tracker)
        default:
            content
                .trackingDeepLinksByDefault(kinds: kinds)
                .tracker(model.tracker)
        }
    }
}

extension View {
    /// The view with `trackDeepLinks(kinds:)` and its default closure, noting the line it is
    /// applied on.
    @MainActor
    func trackingDeepLinksByDefault(kinds: Set<DeepLinkOpened.Kind>) -> some View {
        Model.callSiteLine = #line + 1
        return trackDeepLinks(kinds: kinds)
    }
}

/// The view under the modifier, with the app's own `onOpenURL`.
struct ContentView: View {
    let model: Model
    @Binding var isTracking: Bool
    @State private var taps = 0

    var body: some View {
        VStack(spacing: 8) {
            Button("Count") { taps += 1 }
            Text("taps \(taps)")
                .accessibilityIdentifier("taps")
            Text("appearances \(model.appearances)")
                .accessibilityIdentifier("appearances")
            Button("Toggle tracking") { isTracking.toggle() }
            // Tracks "traffluentdeeplinks sentinel" by hand: a record that comes after any a test
            // expects not to see.
            Button("Sentinel") {
                if let url = URL(string: "traffluentdeeplinks://sentinel"), let opened = try? DeepLinkOpened(url: url) {
                    model.tracker.track(opened)
                }
            }
            Text(isTracking ? "tracking" : "not tracking")
                .accessibilityIdentifier("tracking")
            // "(none)" before the first entry, so that the label, which an empty one isn't, is an
            // accessibility element the tests can find.
            Text(model.log.isEmpty ? "(none)" : model.log.joined(separator: " | "))
                .font(.system(size: 10))
                .accessibilityIdentifier("log")
            Text(model.opened.isEmpty ? "(none)" : model.opened.joined(separator: " | "))
                .font(.system(size: 10))
                .accessibilityIdentifier("opened")
            Text(model.callSite)
                .font(.system(size: 10))
                .accessibilityIdentifier("callsite")
        }
        .padding()
        .onAppear { model.appearances += 1 }
        .onOpenURL { url in
            // A file URL shows as its last component: its full path names the app's container.
            model.opened.append(url.isFileURL ? "file \(url.lastPathComponent)" : url.absoluteString)
        }
    }
}
