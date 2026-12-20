# Migrating from analytics-swift

Move an app's analytics-swift calls and plugins onto Traffluent one call site at a time, while the same Segment source keeps receiving its events.

## Overview

Each part of analytics-swift an app uses has a counterpart here, or a step the app takes itself:

| analytics-swift | Traffluent |
|---|---|
| `analytics.track(name:properties:)` | An `@Event` type, tracked with `track(_:)` (<doc:DefiningEvents>) |
| `analytics.screen(title:)` | `ScreenViewed`, from `trackScreen(_:)` or automatic screen tracking (<doc:TrackingFromViews>, <doc:AutomaticTracking>) |
| `identify`, `alias`, `reset()` | No call: an identifier of the app's own, which it adds, stores, clears and gates with consent (<doc:IdentifyingPeople>) |
| `group(groupId:traits:)` | No call: a property of the events it concerns |
| `Analytics.shared` | A `Tracker` the app builds, reached through `withTracker` or `Tracker.bootstrap` (<doc:TrackingEvents>) |
| `analytics.flush()` | `tracker.flush()` |
| An enrichment plugin | An `Enricher` on the tracker (<doc:SessionsAndStandardContext>) |
| A destination plugin | A `Destination` of your own over the vendor's SDK, or an `HTTPDestination` for the vendor's HTTP API (<doc:ChoosingDestinations>, <doc:WritingAVendorDestination>) |
| The consent plugin | A `Consent` on the tracker, and `accepting(_:)` on destinations (<doc:ConsentGating>) |
| `analytics.enabled = false` | `consent.deny(.analytics)` |
| The Segment destination | `HTTPDestination.segment(writeKey:region:plan:)`, from the [Segment example](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/SegmentSpecEncoding) copied into the app |

### Events

A `track` call with a name and a property dictionary becomes an event type. Give `@Event(name:)`
the name the call sent, so the event keeps arriving under it, and declare a stored property for
each key:

```swift
@Event(name: "Product Added")
struct ProductAdded {
    var sku: String
    var quantity: Int
}

// analytics.track(name: "Product Added", properties: ["sku": "canvas-tote", "quantity": 1])
Tracker.current.track(ProductAdded(sku: "canvas-tote", quantity: 1))
```

Properties are sent under their Swift names, so a key such as `product_id` arrives as
`productID` unless the property is named after the old key. Where a report or a warehouse reads
the old key, keep its spelling. A property may be optional or carry a constraint; a value that
breaks its constraint is rejected before any destination sees it (<doc:DefiningEvents>).

### Screens

A `screen` call becomes `trackScreen(_:)` where a SwiftUI screen's view is placed
(<doc:TrackingFromViews>), or `trackScreensAutomatically` on a window scene for every view
controller (<doc:AutomaticTracking>). Both track `ScreenViewed`, an event named `ScreenViewed` with
one property, `screen`. Destinations receive it as they do any event, so Segment receives a track
call named `ScreenViewed`, not a `screen` call. A screen whose call carried a category or other
properties gets an `@Event` of its own, tracked with `trackOnAppear(_:)`.

### No shared instance

The app builds its tracker at launch and owns it. To reach it from any code, as `Analytics.shared`
did, make it the process's default once, as the app starts:

```swift
let tracker = Tracker(enrichers: [.sessions()])
try Tracker.bootstrap(tracker)  // once, in your App's init()
```

`Tracker.current` then gives it wherever no other tracker is bound. `withTracker` binds another
for one scope, such as a test or a preview, and wins inside it:

```swift
let previewTracker = Tracker()
withTracker(previewTracker) {
    Tracker.current.track(ProductAdded(sku: "canvas-tote", quantity: 1))  // tracked by previewTracker
}
```

SwiftUI views read the tracker from the environment instead (<doc:TrackingFromViews>).

### Identity

Traffluent has no user identity of its own, and no `identify`, `alias` or `reset()`. Its only
identifier is the session's, from `Enricher.sessions()` (module ``/Sessions``): random, held in
memory and replaced each session. An app that identifies its users adds that identifier itself,
with an enricher of its own: it decides where the identifier is stored, clears it at sign-out and
asks the user's consent for it (<doc:IdentifyingPeople>).

The Segment destination, which the
[Segment example](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/SegmentSpecEncoding)
holds, sends none of that. It sends anonymous track calls only, with the record's session as
`anonymousId`: no `identify` call, no `userId` and no traits, whatever identifier the app adds.
Segment counts each session as a user, and nothing links these calls to the `anonymousId` or
`userId` analytics-swift sent. Send the identifier to your own backend, through a destination of
your own, if the app needs it.

### Plugins

An enrichment plugin becomes an `Enricher`. Given to the tracker, it runs on the tracker's worker
as each event is tracked, and sets typed keys on the record's context:

```swift
import Instrumentation

enum StoreRegionKey: ServiceContextKey {
    typealias Value = String
}

let storeRegion = Enricher { context in
    context[StoreRegionKey.self] = "eu-west"
}
let tracker = Tracker(enrichers: [.sessions(), .application(), .device(), storeRegion])
```

`.application()`, `.device()`, `.operatingSystem()`, `.locale()` and `.network()` (module
``/StandardContext``) add the context analytics-swift filled in itself
(<doc:SessionsAndStandardContext>). The Segment destination sends those in the call's `context`,
and no key of your own, so a value Segment must store, like the region above, goes in the event's
properties.

A destination plugin becomes a `Destination`, which receives each batch of records after the
tracker's consent, samplers and enrichers. For a vendor with an SDK of its own, keep the SDK and
write a `Destination` (module ``/Destinations``) that hands each record to it, as the
[PostHog example](https://github.com/Tyler-Keith-Thompson/Traffluent/blob/main/Examples/Sources/PostHogSDKDestination/PostHogDestination.swift)
does with posthog-ios (<doc:WritingAVendorDestination#A-vendor-with-an-SDK>). An `HTTPDestination`
with an encoder of the vendor's HTTP API sends without the SDK, on Linux as well; Traffluent's
`Examples` package holds such encoders to copy (<doc:ChoosingDestinations#Vendors>).

### Consent

The consent plugin's categories become `ConsentCategory` values. Give the tracker a `Consent`
restored from the decisions the app saved, and each event is delivered only once its type's
category is granted. While a category is undecided its events are held. Once it is denied they
are never collected, and those still waiting to be delivered are dropped:

```swift
let consent = Consent([.analytics: .granted])  // the decisions the app saved
let tracker = Tracker(consent: consent, enrichers: [.sessions()])
consent.deny(.analytics)  // the user opts out: analytics events are no longer collected
```

A destination that serves only some categories takes `accepting(_:)`. The Segment destination's
calls carry no `context.consent`: the app decides what reaches Segment (<doc:ConsentGating>).

### Running both during the move

Send Traffluent's events to the source analytics-swift writes to, and move call sites over one at
a time. Each call site that moves stops calling analytics-swift and tracks its event instead, so
the source keeps receiving the event, once, throughout. The
[Segment example](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/SegmentSpecEncoding)
sends to the source's HTTP API: copy its module into the app, and make the destination with the
source's write key. An app that keeps analytics-swift for good can instead
hand each record to it through a destination of its own
(<doc:WritingAVendorDestination#A-vendor-with-an-SDK>). Here, through the example:

```swift
import SegmentSpecEncoding
import TrackingPlans

let plan = try TrackingPlan(schemas: [
    ProductAdded.schema,
    ScreenViewed.schema,
    SessionStarted.schema,
    SessionEnded.schema,
])
let segment = try HTTPDestination.segment(
    writeKey: writeKey,  // the source's, as analytics-swift is configured with
    region: .us,  // or .eu, where the workspace is
    plan: plan)
let tracker = Tracker(enrichers: [.sessions(), .application(), .device(), .operatingSystem(), .locale(), .network()])
let delivery = tracker.records.batch().deliver(to: segment)
```

Run the delivery for as long as the app runs (<doc:GettingStarted>). List each event in the plan
as it moves over: the destination reads properties through it and leaves out, and reports, a
record whose event it doesn't list. The session events are listed because `.sessions()` tracks
them.

Each record reaches the source as a track call: `event` is the event's name, `properties` its
stored properties by name, `messageId` the record's identifier, `timestamp` when it was tracked,
and `anonymousId` its session. `context` holds `app`, `device` (`model` and `type`), `locale`,
`network` and `os` when the standard context enrichers set them, and `ip` as `0.0.0.0`. No
`userId`, `sentAt`, `context.library` or `device.id` is sent, and no `Sensitive` value. A moved
event keeps its name and properties, and the source's downstream destinations still receive it,
with a different identity and context from analytics-swift's. Check what each downstream
destination reads before moving its events. The example's
[README](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/SegmentSpecEncoding) says what else the endpoint receives and how a lost request is reported.
