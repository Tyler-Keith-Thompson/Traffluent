# Examples

A small store app built on Traffluent, with the server it sends its events to and a command-line
run of the same analytics, and destinations for analytics vendors to copy: one over a vendor's
SDK, and encodings of nine vendors' HTTP APIs. It is a SwiftPM package of its own that depends on the library by path
(`..`). The shopper browses products, adds them to a cart, taps a promotion, checks out, signs up,
and chooses what the store may collect.

## Reading the app

Read the app's code in this order, which is the order it builds up in:

1. `Sources/StoreEvents` declares the events with `@Event`, each with a fixed wire name.
   `ProductAddedToCart` constrains its product identifier to a pattern and its quantity to 1
   through 10. `SignedUp` is collected for the `functional` category. Its email address is an
   optional `Sensitive` value, so a record whose email a destination redacted still matches the
   plan. `PromotionTapped` is collected for `advertising`.
2. `Sources/StoreModel` is the store itself: `Product`, `Promotion`, `Cart`, `Order` and
   `Account`. Each change that matters to analytics tracks through `Tracker.current`
   (`try cart.add(product, quantity: 2)`): the app's tracker, which the app bootstraps, or the one
   a test binds with `withRecordingTracker { try cart.add(product, quantity: 2) }` and reads what was
   tracked from. A quantity outside 1 through 10 throws `QuantityOutOfRange` before anything is
   tracked.
3. `Sources/StoreAnalytics` builds the pipeline. `StoreAnalytics` keeps records in a `SegmentStore`,
   gates them with the shopper's `Consent`, adds sessions and standard context
   (`StoreAnalytics.enrichers`), and delivers batches to an `HTTPDestination` with
   `CollectorBatchEncoder` and `redactingSensitiveValues()`. Its `drops` stream merges every drop
   report: rejections, consent, the store, the collector and the delivery's buffer.
   `ConsentPreferences` saves the shopper's decisions and restores them at launch.
   `TrackingPlan.store` is `TrackingPlan()`: every event the app declares, the library's
   included, found in the modules it links; the store keeps the same events with no list.
4. `Sources/StoreViews` holds the SwiftUI screens. Each reads the tracker from the environment and
   is placed with `trackScreen(_:)`. A tracker set for a view tree with `.tracker(_:)`, such as the
   one `trackScreen(_:)` adds the screen's name to or a preview's, doesn't reach code that reads
   `Tracker.current`, so a view binds it around each change to the cart or the account
   (`withTracker(tracker) { cart.startCheckout() }`), and the event carries the screen's name.
   `ConsentPrompt` grants or denies every category, and `ConsentToggle` in the account screen does
   it one category at a time. The checkout is a UIKit view controller where UIKit has window
   scenes, and `trackWindowSceneAutomatically(_:)` turns on automatic screen and control tracking
   there. On the Mac and the watch it is a SwiftUI view that tracks the same events with
   `trackOnTap(_:)` and `trackChange(of:_:)`.
5. `Apps/ExampleApp/StoreApp.swift` is the composition root. It restores consent, builds
   `StoreAnalytics`, makes its tracker the process's default (`Tracker.bootstrap`), keeps the
   `LifecycleObservation` from `trackLifecycle`, starts the delivery, logs every drop, and sets the
   tracker at the root of the views.

## Running it

Start the server with `just serve-example`, then run the app from Xcode (`just generate`) or build
it with a recipe below. The app sends its batches to `http://127.0.0.1:8080/v1/batches`, where the
server's stand-in collector logs each record it receives. Without the server, the app keeps its
records on disk and retries until the server answers.

| Path | What it is |
|---|---|
| `Sources/ExampleServer` | The Hummingbird routes: `POST /v1/batches`, which reads collector batches in a server span joined to the app's trace, and routes that track their own requests (`RequestServed`, `RequestTrackingMiddleware`) |
| `Sources/ServerExample` | The server, on 127.0.0.1:8080 |
| `Sources/CommandLineExample` | A scripted shopping trip through `StoreAnalytics` on any platform, Linux included, printing each batch's body in place of sending it |
| `Sources/StoreTrackingPlan` | The `TrackingPlanCommand` that `export-tracking-plan` and `check-tracking-plan` run |
| `Sources/PostHogSDKDestination` | A destination that hands each record to PostHog's own SDK (below) |
| `Sources/<Vendor>Encoding` | An `HTTPDestination` for a vendor's HTTP API, and its README (below) |
| `TrackingPlan` | The tracking plan as the plugin writes it, with each event's example |
| `Apps/ExampleApp` | The Apple app's source and its Bazel applications for iPhone and iPad, Mac, visionOS and watchOS |
| `scripts/catalyst_app.py` | The same app built for Mac Catalyst |
| `Tests/StoreViewsSimulatorTests` | The UIKit checkout's automatic tracking, in the iOS simulator: its screen view and its order say `Checkout` |

SwiftPM builds and tests the package (`just examples-test`). The Apple apps need application
bundles, which SwiftPM doesn't make, so Bazel builds them from the hand-written `BUILD.bazel` files
here. Every one of those targets is `manual`, so the library's `bazel test //...` leaves them out;
the recipes name them:

| Recipe | Builds |
|---|---|
| `just example-ios` | The iPhone and iPad app, for the simulator |
| `just example-mac` | The Mac app |
| `just example-catalyst` | The iOS app for Mac Catalyst, which rules_apple has no rule for (`scripts/catalyst_app.py`) |
| `just example-visionos` | The visionOS app, for the simulator |
| `just example-watchos` | The watchOS app, for the simulator |
| `just example-linux` | The command-line and server examples and the vendor encodings on Linux, in Docker, then runs the command-line one |
| `just example-server` | The server; `just serve-example` runs it on 127.0.0.1:8080 |
| `just example-ios-test` | Runs `Tests/StoreViewsSimulatorTests` in the iOS simulator, inside the library's test host (`tools/test_host`), which gives windows a scene |
| `just examples` | Every example above, then `just examples-test` |
| `just example-tracking-plan` | Checks the app's events against `TrackingPlan`, writes it again and fails if it changed |

Change an event and `just example-tracking-plan` fails until you write the plan again with
`swift package --allow-writing-to-package-directory export-tracking-plan` from `Examples/` and
commit it with the change.

## Sending through a vendor's SDK

`Sources/PostHogSDKDestination` shows how to use a vendor's own SDK with Traffluent, here PostHog's
posthog-ios. `PostHogDestination` is a `Destination` of a few dozen lines that hands each record
to the SDK as one `capture` call:

```swift
let config = PostHogConfig(projectToken: projectToken, host: "https://eu.i.posthog.com")
config.optOut = true  // nothing is collected before the user decides
PostHogSDK.shared.setup(config)

let postHog = PostHogDestination(plan: try TrackingPlan(), consent: consent, category: .analytics)
Task { await postHog.followConsent() }
let delivery = tracker.records.batch().deliver(to: postHog.accepting(.analytics))
```

Each record goes to the SDK under its session as `distinctId` and `$session_id`, at the time it
was tracked, with its properties read through the plan, its `Sensitive` values left out, and no
person profile. The destination opts the SDK in or out for the category's status when it is made
and as each batch arrives, and `followConsent()` reads the consent's `statuses(of:)` and opts the
SDK out when the user withdraws consent and in again when they grant it. It follows the tracker
running when it starts and ends when that tracker finishes, so start it again for each new tracker.
Make one destination per SDK instance, narrowed with `accepting(_:)` to the category it follows:
the SDK has one opt-in, so two destinations with different categories would undo each other. The
SDK uploads on its own timer; when the delivery finishes, the destination's `finish()` asks it to
upload once more, so the last batch of a finished tracker goes out at once.

`PostHogClient` names the four SDK calls the destination makes. It is `@Mockable`, so
`Tests/PostHogSDKDestinationTests` checks each call against `MockPostHogClient`. The SDK appears
only in this package's `Package.swift`, never in the library's. It builds only on Apple
platforms, so the target compiles to an empty module on Linux.

## Sending through a vendor's HTTP API

For a vendor with no Swift SDK for your platforms, or for a server on Linux, an `HTTPDestination`
sends through the vendor's HTTP API with an encoder of its format. Each `Sources/<Vendor>Encoding`
module is one, written as the library's
[Writing a Vendor Destination](https://tyler-keith-thompson.github.io/Traffluent/documentation/traffluent/writingavendordestination)
guide describes: a throwing factory on `HTTPDestination` that checks the keys and URLs you pass and
fills in the endpoint, the encoder and the vendor's limits; the `BatchEncoder`, built from the
library's `PropertyJSON`; and tests that run `DestinationTesting`'s conformance checks and compare
each request with recorded fixtures byte for byte. Copy the module, its tests and their fixtures
into your app or server, and own them from there: the vendor's API changes on the vendor's
schedule, not Traffluent's.

| Module | Vendor | Factory |
|---|---|---|
| `PostHogEncoding` | PostHog, Cloud or self-hosted | `HTTPDestination.postHog(projectToken:host:plan:)` |
| `AmplitudeEncoding` | Amplitude | `HTTPDestination.amplitude(apiKey:region:plan:)` |
| `MixpanelEncoding` | Mixpanel | `HTTPDestination.mixpanel(projectToken:region:plan:)` |
| `SegmentSpecEncoding` | Segment, RudderStack and Customer.io Data Pipelines | `HTTPDestination.segment(writeKey:region:plan:)`, `.rudderStack(writeKey:dataPlane:plan:)`, `.customerIO(apiKey:region:plan:)` |
| `SnowplowEncoding` | Snowplow | `HTTPDestination.snowplow(collector:vendor:appID:plan:)` |
| `TelemetryDeckEncoding` | TelemetryDeck | `HTTPDestination.telemetryDeck(appID:namespace:testMode:plan:)` |
| `MatomoEncoding` | Matomo | `HTTPDestination.matomo(url:siteID:dimensions:category:plan:)` |
| `HeapEncoding` | Heap | `HTTPDestination.heap(appID:region:plan:)` |
| `AptabaseEncoding` | Aptabase | `HTTPDestination.aptabase(appKey:host:isDebug:plan:)` |

Each keeps the library's rules: a record goes out under its session (`Enricher.sessions()`), or
its own identifier when it has none, and under no identifier of the vendor's or the app's; its
identifier goes out too, so a vendor that deduplicates keeps one copy of a record sent twice; its
properties are read through your `TrackingPlan`; and a `Sensitive` value is never sent. A record
the vendor would refuse is left out and reported on the destination's `dropReports` rather than
failing its batch. Several vendors answer 200 to a request they then drop, such as one with a
wrong key or region, so check the vendor's live view after setting a destination up. Each
module's README says what the vendor receives, what the factory refuses, and which losses the
vendor doesn't report.

Each module takes only the library's products, and swift-crypto for TelemetryDeck's hashed user;
none links a vendor's SDK, and each builds on Linux. Some tests import `Events` with `@testable`,
for a record that reveals its `Sensitive` values, as a tracker's do, with a fixed identifier: only
the library makes one, and SwiftPM builds a dependency testable in debug.

