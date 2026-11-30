# Automatic Tracking

Track screen views, control activations, deep link opens and the app's lifecycle without a call at each place they happen.

## Overview

Each kind of automatic tracking is off until the app turns it on, and each turns off on its own.
None swizzles: the window scene, window, view, delegate or tracker that turns it on owns it.

### Screen views

Screens can track their own views (module ``/AutomaticScreenTracking``: iOS, iPadOS, tvOS,
visionOS, Mac Catalyst and macOS). Nothing is tracked until a window scene, or on macOS a window,
turns it on:

```swift
import AutomaticScreenTracking

// In the scene delegate's scene(_:willConnectTo:options:), beside the scene's tracker:
windowScene.traitOverrides.tracker = tracker
windowScene.trackScreensAutomatically { screen in
    switch screen.name {
    case "DebugMenuViewController": nil  // not tracked
    case "CheckoutView": ScreenViewed(screen: "Checkout")
    default: ScreenViewed(screen: screen.name)
    }
}
```

A screen is a view controller on screen with no child view controller on screen: the one a
navigation controller shows, a tab's, one presented. It tracks `ScreenViewed` as it appears, and
again when a pop or a dismissal reveals it. The screen is named after its controller's type, or,
for a hosting controller, after the SwiftUI view it shows, such as each view a `NavigationStack`
pushes on iOS.

The closure gets each `DiscoveredScreen`, with its name and kind, and returns the event to track,
renamed, or `nil` to skip the screen. Leave the closure out to track every screen under its own
name. `kinds:` turns off UIKit's (or AppKit's) view controllers or SwiftUI's views. A SwiftUI
screen given `trackScreen(_:)` is left to that modifier, so it isn't tracked twice.

Each screen view goes through the tracker the screen's traits hold, so each scene keeps its own. On
macOS, `window.trackScreensAutomatically()` tracks through the tracker the screen's view finds up
its responder chain. A `NavigationStack` there draws what it pushes without a view controller, so
give those views `trackScreen(_:)`. The scene looks at its view controllers after each turn of the
main run loop.

### Control activations

UIKit controls can track their own activations too (module ``/AutomaticControlTracking``: iOS,
iPadOS, tvOS, visionOS and Mac Catalyst). Nothing is tracked until a window scene turns it on:

```swift
import AutomaticControlTracking

// In the scene delegate's scene(_:willConnectTo:options:), beside the scene's tracker:
windowScene.traitOverrides.tracker = tracker
windowScene.trackControlsAutomatically { control in
    switch control.identifier {
    case "debug-menu-button": nil  // not tracked
    case "checkout-button": ControlActivated(control: "Checkout", kind: control.kind)
    case let identifier?: ControlActivated(control: identifier, kind: control.kind)
    case nil: nil  // no identifier: not tracked
    }
}
```

Each time a touch activates a UIKit control in the scene's windows (a button tapped, a switch
flipped), the scene tracks one `ControlActivated`. It is named after the control's
`accessibilityIdentifier`, never its title or other text, and carries the control's kind, the first
public UIKit class it is (`"UIButton"`). The closure gets each `DiscoveredControl`, with its
identifier, kind and screen, and returns the event, renamed, or `nil` to skip it. Leave the closure
out to track every control that has an identifier, under that identifier.

A touch that ends off the control tracks nothing. Neither do activations without a touch, such as
VoiceOver's, nor actions the app sends itself, except to a control the last touch was on and didn't
activate. Each record's context carries the control's screen, the type of the view controller it is
in, as `ScreenKey`, unless the tracker's enrichers set one.

SwiftUI's controls are never tracked automatically: give them `trackOnTap(_:)`. A UIKit control
inside a SwiftUI view is left out with them. Each activation goes through the tracker the control's
traits hold, so each scene keeps its own. The scene adds a gesture recognizer to each of its
windows that notes the control a touch begins on and never recognizes, so it holds up no touch, and
adds a target to that control. macOS has no equivalent: an `NSControl` has one target, so give its
controls `track(_:)` (<doc:TrackingFromViews>).

### Deep links

The links the app is opened with can track themselves too (module ``/DeepLinkTracking``: every
Apple platform; its event builds on Linux too). Nothing is tracked until the app turns it on. In
SwiftUI, a modifier at the root of each scene's views turns it on:

```swift
import DeepLinkTracking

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
```

The modifier tracks through the tracker its environment holds, so `.tracker(_:)` goes after it,
outside: applied the other way round, `.tracker(_:)` sets the tracker only for the views inside.

Each link the scene is opened with tracks one `DeepLinkOpened`, which holds the link's scheme, host
and path and never its query or fragment: `myapp://Shop/item/42?token=x#reviews` tracks the scheme
`"myapp"`, the host `"shop"` and the path `"/item/42"`. A query or fragment carries tokens and
campaign identifiers, so an app that wants a campaign parameter tracks it as a typed property of an
event of its own. The user, password and port are left out too, and so are a user and password
written where a URL without a host would have one (`myapp:ana:secret@shop/item` tracks the path
`"shop/item"`) and each path segment's parameters (`/a;jsessionid=ABC123/item` tracks `"/a/item"`).

The scheme and host are lowercased, and the path stays percent-encoded as the link has it. The host
stays percent-encoded too, its escapes lowercased (`myapp://caf%C3%A9/x` tracks the host
`"caf%c3%a9"`), and a host outside ASCII is encoded as each platform's Foundation encodes it:
`myapp://bücher/x` tracks `"xn--bcher-kva"` on Apple platforms and `"b%c3%bccher"` on Linux. A link
with no host, such as `myapp:/item/42`, has a `nil` host.

The path is tracked as the link has it, and some links carry a secret there: a sign-in, password
reset or invitation universal link, such as `https://example.com/reset/9f8a…`. The closure gets
each link and returns the event, with such a route renamed, as above, or a path with an identifier
renamed (`/item/42` to `/item/:id`), or `nil` to skip the link. Leave the closure out to track
every link as it is.

A file the system hands the app ("Open in…", the share sheet, a document opened in the Finder)
arrives through the same callbacks as a link, as a file URL. It is never a deep link open:
`DeepLinkOpened(url:)` throws `NotADeepLink` for one, and the module's calls skip a link for which
the closure throws.

SwiftUI calls every `onOpenURL` handler in the scene's views with each link, so the app's own
handlers still run, and this one runs beside them. Apply it once per scene: a second one tracks
each link twice. SwiftUI hands a universal link to `onOpenURL` as a URL, so the default tracks
those too. An app that already takes its universal links through
`onContinueUserActivity(NSUserActivityTypeBrowsingWeb)` passes `kinds: [.openURL, .browsingWeb]`.
Don't add `.browsingWeb` otherwise: the modifier then registers a browsing-web activity handler,
and once a scene has one, SwiftUI hands it universal links as activities, no longer as URLs to the
app's own `onOpenURL`. `kinds: []` turns deep link tracking off, and changing the kinds while the
app runs keeps the views' state.

A UIKit app forwards its scene delegate's links to the scene, which tracks them through the tracker
its traits hold:

```swift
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
```

A UIKit app without scenes gets its links in its application delegate's
`application(_:open:options:)`. A `UIApplication` has no traits to hold a tracker, so the module
has no call for it: such an app tracks the event on its own tracker,
`if let opened = try? DeepLinkOpened(url: url) { tracker.track(opened) }`.

An AppKit app forwards its application delegate's links to the application, which tracks them
through the delegate's tracker when the delegate is a `TrackerProviding`:

```swift
func application(_ application: NSApplication, open urls: [URL]) {
    application.trackDeepLinks(urls)
}
```

Its `application(_:continue:restorationHandler:)` forwards a universal link to
`application.trackDeepLink(userActivity)` the same way. Each of these calls takes the same
closure as the modifier. In a Mac app with SwiftUI's lifecycle, the application delegate is
SwiftUI's own object, even with an `@NSApplicationDelegateAdaptor`, so its links would go through
the bootstrapped tracker, or none: give the scene's root view `trackDeepLinks()` instead.

### App lifecycle

The app's lifecycle can track itself too (module ``/LifecycleTracking``: every platform). Nothing
is tracked until the app turns it on as it launches, and keeps what that returns:

```swift
import LifecycleTracking

let store = try SegmentStore()  // every @Event, and the lifecycle's own events
let tracker = Tracker(store: store)
// In the application delegate's application(_:didFinishLaunchingWithOptions:), kept beside the tracker:
let lifecycle = tracker.trackLifecycle(
    kinds: [.installed, .updated, .opened, .backgrounded],
    versionStore: FileVersionStore(directory: store.directory)
)
let delivery = tracker.records
    .batch(strategy: .either(.count(20), .time(interval: .seconds(30), clock: ContinuousClock()), .lifecycle))
    .deliver(to: ConsoleDestination())
```

As it starts, it compares the app's version (`CFBundleShortVersionString`, or `version:`) with the
one its `VersionStore` saved at the last launch. No saved version tracks `ApplicationInstalled`; a
different one tracks `ApplicationUpdated(previousVersion:version:)`; the same one tracks neither.
The store keeps the version and nothing else. `FileVersionStore` keeps it in a file beside the
records, `InMemoryVersionStore` keeps it in memory for tests, and any type of yours can conform.

Then it tracks `ApplicationOpened(fromBackground: false)`. After that, from `UIApplication`'s,
`WKApplication`'s or `NSApplication`'s notifications, it tracks `ApplicationBackgrounded`,
`ApplicationOpened(fromBackground: true)` and, where the platform reports it,
`ApplicationTerminated`, each once per transition. A scene-based app gets one transition for the
whole app, not one per scene. On macOS, another app becoming active counts as the background.
`kinds:` turns kinds off. On Linux, a server or tool calls `await lifecycle.finish()` as it ends,
which tracks `ApplicationTerminated`.

As the app leaves the foreground, it waits for the tracker's worker to write every record tracked
so far to the store, then calls the store's `synchronize()`. A record accepted before the app went
to the background survives the app being killed there. A delivery batched with `.lifecycle` sends
what is pending as it reads the `ApplicationBackgrounded` record. The notification's handler only
hands the transition on: the work runs on a task of its own, never on the main thread, and on
platforms that suspend apps it holds background time from `ProcessInfo.performExpiringActivity`
until it is done.
