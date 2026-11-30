# AptabaseEncoding

An example of an `HTTPDestination` for Aptabase, to copy into your app or server: a factory that
checks what you pass it and fills in the vendor's endpoint, an encoder for its HTTP API, its batch
limits and its errors, with tests that run `DestinationConformance` and pin the bytes the vendor
receives. It is example code, built and tested in Traffluent's `Examples` package, not a product of
the library. When the vendor's own Swift SDK runs on your platforms, prefer it, through a
`Destination` that hands each record to it (`Sources/PostHogSDKDestination`).

## Sending to Aptabase

To send to Aptabase, make the destination with
`HTTPDestination.aptabase(appKey:host:isDebug:plan:)` (this module). The app
key says where it posts: an `A-EU-` key to `https://eu.aptabase.com/api/v0/events`, an `A-US-` key
to `https://us.aptabase.com/api/v0/events`, and a self-hosted `A-SH-` key to `/api/v0/events`
under the `host` you pass, which must be `https`. It sends the key in the `App-Key` header field
and no trace context, and splits each batch into requests of at most 25 events, the most Aptabase
takes, and 1,000,000 bytes, the encoder's own bound. Aptabase's own SDKs ship the app key in every
app, so it is no secret, and the destination builds on every platform. The factory throws for a
key that is empty or only whitespace, isn't `A-`, a region, `-` and ASCII letters and digits, or
has a region other than `EU`, `US`, `SH` and `DEV`; for a self-hosted key without a host, or a
cloud key with one; and for a host that isn't a plain `https` URL. `isDebug` has no default: pass
`true` for builds whose events only Aptabase's Debug mode should show, such as debug builds.

```swift
let plan = try TrackingPlan()
let aptabase = try HTTPDestination.aptabase(
    appKey: appKey,  // from the app's Instructions page: A-EU-…, A-US-… or A-SH-…
    isDebug: false,  // true for builds whose events only Debug mode should show
    plan: plan)
let tracker = Tracker(enrichers: [.sessions(), .application(), .device(), .operatingSystem(), .locale()])
let delivery = tracker.records.batch().deliver(to: aptabase)
```

Aptabase counts users itself: its server hashes each request's IP address and `User-Agent` with a
salt it changes every day, so a user is one address and client on one day, and no identifier the app
sends changes that. It also looks up each request's IP address and stores its country and region
with every event in the request. The record's session (`Enricher.sessions()`) is its `sessionId`, as
a lowercase UUID, and nothing else identifies it: no vendor identifier, device identifier, account
or trace context. A record with no session, from a tracker without `.sessions()`, is a session of
its own, by its identifier; a record a store recovered keeps its session.

Each event's `eventName` is the event's name and its `timestamp` the record's. Its `props` are its
properties, flattened into dotted names (`cart.size`, `tags.0`), as Aptabase keeps only a
placeholder for an object or array: a boolean stays a boolean, which Aptabase stores as `true` or
`false`, and `nil` is left out. Its `systemProps` are the standard context: `osName`, `osVersion`,
`appVersion`, `appBuildNumber`, `deviceModel` and `locale`, which Aptabase's dashboard breaks its
counts down by, so give the tracker the standard context enrichers, or those breakdowns are empty. A
value longer than Aptabase takes, such as a build number over 20 characters, is left out and the
event sent without it, as Aptabase would refuse the whole request. They also hold `isDebug`, as you
pass it, as Aptabase shows debug events only in its Debug mode and keeps them for months rather than
years, and `sdkVersion`, `Traffluent`, which Aptabase requires and keeps but its events dashboard
doesn't show. A `Sensitive` value is never sent, whatever the record reveals.

The encoder leaves out the same records as Traffluent's collector encoder (one the plan doesn't
describe, one whose event isn't `Encodable`, one holding a value JSON can't, and one whose timestamp
has no ISO 8601 form), and also one whose event name is only whitespace or over the 60 characters
Aptabase takes, for which it would refuse the whole request; one with a property name that is empty,
only whitespace or over 40 characters, or a string value over 180, counted in UTF-16, which Aptabase
would drop or cut short; one with a number of magnitude 2⁹⁶ or more, past the .NET `decimal`
Aptabase stores; one whose values flatten to one name twice; one whose timestamp is outside the
years 1 to 9999; one tracked more than 23 hours before its batch is encoded, as Aptabase drops an
event more than a day old while answering 200; and one too large for a request (`oversized`). The
destination reports each on `dropReports` as `HTTPDropReport.skipped(_:)`, and a request still
failing 23 hours after its oldest record as `HTTPDropReport.deadlineExceeded(deadline:recordIDs:)`.

Aptabase answers 200 to a key of no app, and to one of an account it has locked, such as one past
its plan's monthly events, and stores nothing. Its body then holds an error, so the destination
drops the request and reports it as `HTTPDropReport.rejectedInBody` with Aptabase's error. Check
that the first events reach the app's Live View all the same. It doesn't remove duplicates, so a
record sent again, after a retry whose answer was lost or a store's redelivery, is counted twice. It
takes 20 requests a second from one IP address and answers 429 past it, which the destination
retries on its backoff. It answers 418 when a request's body arrives slower than 60 bytes a second
after a 10-second grace period, as over a poor connection, and the destination retries that on its
backoff too, until the request's deadline.
