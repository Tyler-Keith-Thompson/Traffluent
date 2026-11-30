# Choosing Destinations

Deliver events to your logs, your traces, a server or memory, and decide what each destination may see.

## Overview

A `Destination` is a plain sink: `deliver(to:)` hands it each batch of records. Traffluent ships a
few, each in a module of its own, so an app links only the ones it uses.

### Logs and traces

To see events beside your logs or traces, deliver to `LoggerDestination(logger:)` (module
``/LoggingDestinations``) or `SpanEventDestination(tracer:)` (module ``/TracingDestinations``).
Only apps that use swift-log or swift-distributed-tracing this way link them. A span event joins
the span that was active when the event was tracked, even if delivery runs later.

### A server

To send batches to a server, deliver to `HTTPDestination(endpoint:headerFields:encoder:)` (module
``/HTTPDestinations``). It posts each batch as one request whose body is what your `BatchEncoder`
writes for it, so events need no `Codable` conformance and the wire format is yours. It sends with
`URLSession` by default, or through any `HTTPTransport` you pass as `transport:`.

A send that gets no response, or a 5xx, 408 or 429 status, is sent again after a wait, until it is
answered with 2xx. So is one answered with a status your encoder lists in its
`transientStatuses`, for a server that answers another failure to a request worth sending again.
Your encoder's `outcome(of:for:)` reads each 2xx answer's body: return `.delivered` for a server
that stores whatever it answers 2xx to, `.rejected(reason:)` for an answer that says nothing was
stored, which the destination drops and reports as `HTTPDropReport.rejectedInBody`, or
`.transient(reason:)` for one worth sending again, which it retries like a 5xx.
The nominal waits start at 1 second and double up to 60 seconds, and each wait is a random one
shorter than that (full jitter), so apps refused at the same moment don't all retry at the same
moment. Pass an `ExponentialBackoff` as `backoff:` for other waits, `jitter: .none` for the nominal
ones, and in tests a test clock as `clock:` and a seeded generator as `randomNumberGenerator:`. The
destination takes the next batch only once this one arrives, so a tracker's store keeps its records
until then, and a batch still being retried when the app ends is sent again on the next launch.
Other destinations aren't held up.

Meanwhile the delivery's later batches wait in this destination's buffer of `batchBufferLimit`
batches, which drops its oldest when full. With a store, the records of a dropped batch aren't
lost: once the destination has caught up, the delivery reads them back from the store and sends
them to that destination alone, in the same run. They keep their context (session, screen, sample
rate and trace), which the delivery holds on to while the events wait in the store. A destination
so far behind that more than ten buffers' worth of its batches are dropped gets the oldest of them
on the next launch instead. Without a store, a dropped batch's records are gone, so give the
tracker a store if the app may be offline for long (<doc:PersistingRecords>). To hear about each
drop, read the delivery's `bufferDropReports`:

```swift
let delivery = tracker.records.batch().deliver(to: collector)
let bufferDrops = delivery.bufferDropReports
let watching = Task {
    for await drop in bufferDrops where drop.storedRecordCount < drop.recordCount {
        print("Lost \(drop.recordCount - drop.storedRecordCount) events tracked from \(drop.timestamps.lowerBound)")
    }
}
```

A report names the destination by its place in `deliver(to:)`'s list, counting from 0. It also
gives how many records were dropped, when they were tracked, and how many of them a store keeps
to send again. Drops no one has read yet merge into one report per destination, so a report may
count several batches. The delivery logs each drop too. Its reports end once the delivery is
gone, and a delivery built to replace one has reports of its own. One task reads them at a time,
as with every report stream the library hands out: a second reader waits its turn.

An app that builds a new delivery each time one stops, to restart it after a failure or as it
returns to the foreground, forwards each delivery's reports into one queue of its own, an
`AsyncQueue` it writes through `AsyncQueue.Continuation`, and reads that queue in one place. Hand
the queue each delivery's `bufferDropReports` as the delivery starts, and read each in a task of a
task group, so the queue ends only once every delivery's reports have.

Some batches won't succeed if sent again, so they are dropped: one the endpoint answers with any
other status, one whose request the transport can never send (a malformed URL, a scheme it doesn't
support, or an `http` URL that App Transport Security refuses), and one the encoder can't encode.
The destination logs each at error level and reports it on `dropReports`, with the records'
identifiers and the status, the transport's reason or the encoder's error. Cancelling the delivery
stops the retries.

A request can carry a deadline, the latest time it may be sent, which an encoder sets for a vendor
that misdates or ignores events past some age while still answering 2xx. The destination reads its
`now:` clock before every attempt, the first included, and once the deadline has passed it stops
sending the request and reports it as `HTTPDropReport.deadlineExceeded(deadline:recordIDs:)`. The
Google Analytics encoder sets one; a request without one is retried for as long as it takes.

The bootstrapped tracing instrument, or the one you pass as `instrument:`, injects the trace
context of each request's first record into its header fields, so a server that extracts it joins
the request to the app's trace. The encoder's `Content-Type` always wins, and with no instrument
bootstrapped no header is added. Only the first record's context travels in the header fields;
write each record's context into the body if the server needs it.

To send to a self-hosted TraffluentCollector, give `HTTPDestination` a
`CollectorBatchEncoder(plan:)` (module ``/CollectorEncoding``) as its encoder, and the collector's
API key as an `Authorization: Bearer` header field. It writes the collector's ingest format: each
record's identifier (which a redelivered record keeps), its event's name and version, its
timestamp and redelivery marker, its properties read through the event's schema in your
`TrackingPlan`, and its standard context and trace context. A `Sensitive` value is sent only while
the record reveals it.

A record the encoder can't write is left out of the request, and the rest of its batch is sent.
That happens when the plan has no schema for the record's event at its version (an event that
conforms to `Event` by hand, left out of a list-free `TrackingPlan()`), when the event isn't
`Encodable`, when a value has no JSON form, such as a NaN, or when the record's timestamp has no
ISO 8601 form (NaN, infinite, or more than `Int64.max` milliseconds from 1970, as a faulty clock
can return). The destination logs each skipped record at error level and reports it on
`dropReports` as `HTTPDropReport.skipped(_:)`. A batch with no record the encoder can write sends
nothing.

### Vendors

A vendor with a Swift SDK for your platforms is used through that SDK. Keep the SDK in your app,
set it up as the vendor says, and deliver to a `Destination` of your own that hands each record to
it. Traffluent's typing, consent, sampling, enrichment and storage happen before the records reach
the SDK, so the SDK sends what the pipeline lets through and nothing more.
<doc:WritingAVendorDestination> shows how, and the
[PostHog example](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/PostHogSDKDestination)
is one to copy.

A vendor without an SDK for your platforms, or a server on Linux, sends through the vendor's HTTP
API instead: an `HTTPDestination` whose encoder writes the vendor's format, as
<doc:WritingAVendorDestination#A-vendor-without-one> describes. Traffluent ships one such encoding,
Google Analytics 4's, for a server (below). Encodings of other vendors' HTTP APIs are examples in
Traffluent's `Examples` package, each a module to copy into your app or server with its tests, and
a README saying what the vendor receives:

| Vendor | Example | Factory |
|---|---|---|
| PostHog | [PostHogEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/PostHogEncoding) | `HTTPDestination.postHog(projectToken:host:plan:)` |
| Amplitude | [AmplitudeEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/AmplitudeEncoding) | `HTTPDestination.amplitude(apiKey:region:plan:)` |
| Mixpanel | [MixpanelEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/MixpanelEncoding) | `HTTPDestination.mixpanel(projectToken:region:plan:)` |
| Segment, RudderStack and Customer.io Data Pipelines | [SegmentSpecEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/SegmentSpecEncoding) | `HTTPDestination.segment(writeKey:region:plan:)`, `.rudderStack(writeKey:dataPlane:plan:)`, `.customerIO(apiKey:region:plan:)` |
| Snowplow | [SnowplowEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/SnowplowEncoding) | `HTTPDestination.snowplow(collector:vendor:appID:plan:)` |
| TelemetryDeck | [TelemetryDeckEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/TelemetryDeckEncoding) | `HTTPDestination.telemetryDeck(appID:namespace:testMode:plan:)` |
| Matomo | [MatomoEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/MatomoEncoding) | `HTTPDestination.matomo(url:siteID:dimensions:category:plan:)` |
| Heap | [HeapEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/HeapEncoding) | `HTTPDestination.heap(appID:region:plan:)` |
| Aptabase | [AptabaseEncoding](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/AptabaseEncoding) | `HTTPDestination.aptabase(appKey:host:isDebug:plan:)` |

### Google Analytics

An app's events reach a Google Analytics 4 web stream through TraffluentCollector, which forwards
the records it accepts over the Measurement Protocol. The app holds no Google secret: it sends to
the collector with a `CollectorBatchEncoder`, as in <doc:ChoosingDestinations#A-server>, and its
tracker's sessions enricher gives each record the session the collector sends as its `client_id`.
In the app, in Swift:

```swift
let plan = try TrackingPlan()
let collector = HTTPDestination(
    endpoint: collectorURL,  // https://collector.example.com/v1/batches
    headerFields: [.authorization: "Bearer \(apiKey)"],  // the collector's API key, not Google's
    encoder: CollectorBatchEncoder(plan: plan))
// The sessions enricher gives each record the session the collector sends as its client_id.
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: collector)
```

The measurement ID, the API secret and the region are set in the collector's environment, not in
Swift and not in the app:

```sh
SERVER_GA4_MEASUREMENT_ID=G-ABC123                 # the web stream's measurement ID
SERVER_GA4_API_SECRET=replace-with-the-api-secret  # one of that stream's Measurement Protocol API secrets
SERVER_GA4_REGION=global                           # or eu; global when unset
SERVER_TRACKING_PLAN=/srv/tracking-plan            # the exported plan, required to forward
```

The measurement ID and the API secret are set together; with neither set, nothing is forwarded.
The collector refuses to start when only some are set, when the region is neither
`global` nor `eu`, or when it has no tracking plan, which marks the properties it must never send.
Its `GET /v1/admin/forwarding` route and Forwarding screens report the stream, the region, the
pending, forwarded and skipped counts and the last failure, and never the API secret.

The collector writes the same requests as this section's encoder below: the session as
`client_id`, a version 7 session's start as `session_id`, `timestamp_micros`, ad consent denied,
and the properties as `params`, flattened with `_`, with nulls and every property the plan marks
sensitive left out. It sends no `user_id`, user properties, location, device or other context
value. It skips the records the encoder below leaves out for Google Analytics' naming and size
rules, and a record more than 72 hours older or 15 minutes newer than the moment it is encoded;
the collector logs and counts each, and the app's `dropReports` don't hear of them. It queues only
the records the plan accepted and it stored for the first time, so rejected records and the records
of a batch the app sends again are never forwarded, and neither are records stored before forwarding was
configured. It forwards from that durable queue, and sends a record again when a post fails or the
collector stops before settling it, so one Google stored before the answer was lost is counted
twice. The Measurement Protocol answers 2xx even for a wrong measurement ID or API secret: check
the property's Realtime report after setting the variables.

To send from a server of your own instead, such as a relay in front of Google Analytics, make the
destination there with `HTTPDestination.googleAnalytics(measurementID:apiSecret:region:plan:)`
(module ``/GoogleAnalyticsEncoding``); the rest of this section describes it. It posts to the
Measurement Protocol's `/mp/collect` endpoint: `.global` for Google's default, or `.eu` to have
Google collect the data in the EU. The destination sends no trace context in the header fields,
and splits each batch into requests of one client's events, at most 25 events and 100 KB each.

The Measurement Protocol takes only requests carrying one of the stream's API secrets, and anyone
who holds that secret can send events to the property, spam included. An app's binary can be read,
so a secret shipped in one is public. The module is therefore compiled for macOS and Linux alone:
an app for iOS, iPadOS, tvOS, watchOS, visionOS or Mac Catalyst that calls the factory fails to
compile. A Mac app compiles the factory, but the factory refuses it at run time, throwing
`GoogleAnalyticsSetupError.appBundle` when the main bundle is an `.app` or an `.appex`. The factory
also throws for an empty measurement ID, for one that isn't `G-` followed by uppercase letters and
digits, and for an empty API secret. The secret is in every request's URL, so don't log the
destination, its requests or a transport's URLs.

A relay reads each body the app sent back into records with a `CollectorBatchDecoder` (module
``/CollectorEncoding``), which keeps each record's identifier, timestamp and event and the app's
`SessionKey`, and hands the records to the destination's `receive(_:)`. The GoogleAnalyticsEncoding
module's article shows one. It doesn't track them again through a tracker with `.sessions()`, which
would send every user of the app as one `client_id`. A server that tracks its own events does use a
tracker:

```swift
let plan = try TrackingPlan()
let googleAnalytics = try HTTPDestination.googleAnalytics(
    measurementID: measurementID,  // the web or data stream's, G-…
    apiSecret: apiSecret,  // from the server's configuration, never an app's
    region: .global,  // or .eu, to have Google collect the data in the EU
    plan: plan)
// A server tracking its own events: its sessions are the server's.
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: googleAnalytics)
```

Each request's `client_id` is the record's session (`Enricher.sessions()`), written as the two
halves of its UUID in decimal joined by a period, the form the Measurement Protocol asks for, and
each event's `session_id` parameter is the session's start in Unix milliseconds. No `user_id`,
user properties, location, IP address, device or user agent is sent, nor the vendor identifier,
the trace context, the standard context or your own context keys. Every request sends ad consent
as denied. Google Analytics counts a user per `client_id`, so each session is one user in its
reports, and so is each record sent without a session, which goes out under its own record
identifier. Without `engagement_time_msec`, which Traffluent doesn't measure, the events don't
count toward engagement time or engaged sessions, and the Realtime and Users reports can show no
users while events arrive: check the event counts instead.

The Measurement Protocol has no field that identifies an event, so Google Analytics counts every
event it receives. A record sent again, by a retry after Google stored it, by a delivery that
sends a cancelled batch again, or by a store's redelivery after a relaunch, is counted twice.

A `Sensitive` value is never sent, whatever the record reveals. Google Analytics takes only
strings, numbers and booleans as parameters, so a nested value is spread into a parameter for each
value it holds, named after its path joined by `_`. The encoder leaves out the same records as the
collector's encoder, and also one that breaks a Measurement Protocol rule: an event or parameter
name longer than 40 bytes, not starting with a letter, or holding anything but letters, numbers
and `_`; a name Google Analytics keeps for itself, or takes only from an app stream
(`session_start`, `error`, `screen_view`, a `firebase_`, `ga_` or `google_` parameter); more than
25 parameters; a string longer than 100 bytes, though a Google Analytics 360 property takes 500
characters; and a record tracked more than 71 hours before its batch is encoded, an hour short of
the 72 Google Analytics takes, or more than 15 minutes after. Google Analytics answers 2xx to such an event and, under its default relaxed
validation, stores it without the offending parameter or under a name it never checked, so the
encoder reports the record rather than send it. The destination reports each on `dropReports` as
`HTTPDropReport.skipped(_:)`, and the encoder logs a notice for each such name in the plan when the
destination is made.

The Measurement Protocol doesn't report any loss. It answers 2xx to every request it receives,
including one it can't read and one with a wrong measurement ID or API secret, and stores nothing
for them, so check the property's Realtime event counts after setting the destination up. Its
validation server, `/debug/mp/collect`, checks a body's shape but not the measurement ID or the
API secret. A request is encoded once and retried as it is, so each request's deadline is 71 hours
after its oldest record was tracked: one still failing by then isn't sent again, which would have
Google Analytics store its oldest records as 72 hours old. The whole request is dropped, its younger
records too, and reported as `HTTPDropReport.deadlineExceeded(deadline:recordIDs:)`.

### Memory

To read what was tracked inside the app, deliver to an `InMemoryDestination` as well (module
``/Destinations``): for an event inspector in a debug build, a recent-activity view, a SwiftUI
preview, or a test of what your code tracks. It keeps the newest 1,000 records, or as many as you
pass as `capacity:`, dropping the oldest across batches; `InMemoryDestination.unbounded()` keeps
every one. Read it with `events(of: SignedUp.self)`, `records` or `batches`, or wait on
`deliveries`, which announces each batch to one reader at a time: a second waits its turn until the
first one's iteration ends or its iterator is released. A reader that stops calling `next()` but
keeps its iterator keeps the turn.

### Sensitive values and call sites

A property that destinations shouldn't see unless they must is a `Sensitive` value. A destination
reads it only through the record, with `reveal(_:)`, and printing or mirroring it shows
`<redacted>`. `redactingSensitiveValues()` makes a destination's records reveal nothing, and
`droppingCallSite()` removes their call sites. Every other destination receives both:

```swift
@Event
struct SignedIn {
    var email: Sensitive<String>
}

let backend = InMemoryDestination()
let vendor = InMemoryDestination()
let tracker = Tracker()
let delivery = tracker.records.batch().deliver(
    to: backend,
    vendor.redactingSensitiveValues().droppingCallSite()
)
tracker.track(SignedIn(email: Sensitive("ada@example.com")))
await tracker.finish()
try await delivery.execute()
let event = backend.events(of: SignedIn.self)[0]
let email = backend.records[0].reveal(event.email)    // "ada@example.com"
let redacted = vendor.records[0].reveal(event.email)  // nil
let callSite = vendor.records[0].sourceLocation       // nil
```

`accepting(_:)` narrows a destination to the consent categories it serves (<doc:ConsentGating>).

### Context for one destination

An enricher given to the tracker runs on its worker, so every destination sees what it sets. To
add a value that only one destination should receive, such as a deployment region your own backend
reads, apply `enriched(by:)` to that destination:

```swift
import Instrumentation

enum RegionKey: ServiceContextKey {
    typealias Value = String
}

let backend = InMemoryDestination()
let vendor = InMemoryDestination()
let tracker = Tracker()
let delivery = tracker.records.batch().deliver(
    to: backend.enriched(by: Enricher { $0[RegionKey.self] = "eu-west" }),
    vendor
)
tracker.track(SignedUp(plan: "pro"))
await tracker.finish()
try await delivery.execute()
let region = backend.records[0].context[RegionKey.self]       // "eu-west"
let vendorRegion = vendor.records[0].context[RegionKey.self]  // nil
```

The enricher runs as the delivery hands each batch to that destination, so it reaches every record
the destination receives, however the event was tracked: through any copy of the tracker, from a
detached task handed the tracker, or recovered by a store after a relaunch. That makes it the place
for values about the destination or the delivery, such as a region or a deployment tag, and not for
values about the event. A record recovered after a relaunch would get this run's app version, and
the network connection at upload rather than when it was tracked, so keep the standard context
enrichers and `.sessions()` on the tracker. Records an enricher adds before a record, as the
sessions enricher adds `SessionStarted`, are left out at a destination, since they would skip the
tracker's consent, samplers and store, and `enriched(by:)` logs a warning when given one.

Combined with the other modifiers, the one applied last sees each record first. Under
`redactingSensitiveValues()` a `Sensitive` value the enricher sets stays hidden in either order,
and inside `accepting(_:)` the enricher runs only on the records accepted. For which enricher has
the last word on a key, see "Context and enrichers" in <doc:TrackingEvents>.
