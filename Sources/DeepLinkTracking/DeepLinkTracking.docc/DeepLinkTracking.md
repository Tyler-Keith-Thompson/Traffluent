# ``DeepLinkTracking``

Track a deep link open each time the app is opened with a link, without a call in each handler.

## Overview

Use this module when an app should track the links it's opened with: a link of its own URL scheme,
or a universal link. A SwiftUI scene turns it on with a modifier, and a UIKit scene delegate or an
AppKit application delegate forwards its callbacks to it. ``DeepLinkOpened``, the event it tracks,
builds on every platform, so a tracking plan or a server can name it.

Nothing is tracked until the app turns it on. Each open tracks the link's scheme, host and path,
never its query or fragment, which carry tokens and campaign identifiers:

```swift
import DeepLinkTracking
import SwiftUI

struct StoreScene: Scene {
    let tracker: Tracker

    var body: some Scene {
        WindowGroup {
            ContentView()
                .trackDeepLinks()  // myapp://shop/item/42?token=x tracks scheme "myapp", host "shop", path "/item/42"
                .tracker(tracker)  // outside the modifier, so its environment holds the tracker
        }
    }
}
```

SwiftUI calls every `onOpenURL` handler in the scene with each link, so the app's own handlers
still run, and this one beside them. Give `trackDeepLinks` a closure to rename a link's path or
skip it, and rename or skip every route that carries a secret in its path, such as a password
reset link (`https://example.com/reset/9f8a…`). A file the system hands the app arrives as a file
URL, which is never a deep link open: ``DeepLinkOpened/init(url:)`` throws ``NotADeepLink`` for
one, and the module's calls skip it. A UIKit scene delegate forwards `scene(_:openURLContexts:)`,
`scene(_:continue:)` and the options of `scene(_:willConnectTo:options:)` to the scene's
`trackDeepLinks` and `trackDeepLink`, and an AppKit application delegate forwards `application(_:open:)` to
`NSApplication`'s `trackDeepLinks(_:)`. Each goes through the tracker of the view's environment,
the scene's traits or the application delegate.

The guide
[Automatic Tracking](https://tyler-keith-thompson.github.io/Traffluent/documentation/traffluent/automatictracking)
also covers screen views, control activations and the app's lifecycle.

## API

The documentation site is built on Linux, where the SwiftUI, UIKit and AppKit calls aren't there,
so their symbols have no pages of their own here. Their doc comments are in the sources, and Xcode
shows them for an Apple target.

### The event

- ``DeepLinkOpened``
- ``NotADeepLink``

### SwiftUI

- `View.trackDeepLinks(kinds:_:)`
- `DeepLinkOpened.Kind`

### UIKit

- `UIScene.trackDeepLinks(_:)`, for `UIOpenURLContext`s and `UIScene.ConnectionOptions`
- `UIScene.trackDeepLink(_:)`, for an `NSUserActivity` or a `URL`

### AppKit

- `NSApplication.trackDeepLinks(_:)`
- `NSApplication.trackDeepLink(_:)`
