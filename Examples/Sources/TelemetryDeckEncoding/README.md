# TelemetryDeckEncoding

An example of an `HTTPDestination` for TelemetryDeck, to copy into your app or server: a factory
that checks what you pass it and fills in the vendor's endpoint, an encoder for its HTTP API, its
batch limits and its errors, with tests that run `DestinationConformance` and pin the bytes the
vendor receives. It is example code, built and tested in Traffluent's `Examples` package, not a
product of the library. When the vendor's own Swift SDK runs on your platforms, prefer it, through a
`Destination` that hands each record to it (`Sources/PostHogSDKDestination`).

## Sending to TelemetryDeck

To send to TelemetryDeck, make the destination with
`HTTPDestination.telemetryDeck(appID:namespace:testMode:plan:)` (this module).
It posts to Ingest API v3 at `https://nom.telemetrydeck.com/v3/<namespace>/`, sends no trace
context in the header fields, and splits each batch into requests of at most 100 signals, as
TelemetryDeck's SwiftSDK sends them, and 1,000,000 bytes, the encoder's own bound, as TelemetryDeck
documents no limit on a request. The app ID is in every app TelemetryDeck's own
SDKs ship, so it is no secret, and the destination builds on every platform. The factory throws
for an app ID that is empty or only whitespace, and for a namespace that holds anything but ASCII
letters, digits, `.`, `_` and `-`, or is `w`, `.` or `..`. `testMode` has no default: pass `true`
for builds whose signals only TelemetryDeck's Test Mode should show, such as debug builds.

```swift
let plan = try TrackingPlan()
let telemetryDeck = try HTTPDestination.telemetryDeck(
    appID: appID,  // from the app's settings in the TelemetryDeck dashboard
    namespace: "com.example",  // your organization's namespace
    testMode: false,  // true for builds whose signals only Test Mode should show
    plan: plan)
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: telemetryDeck)
```

The record's session (`Enricher.sessions()`) is its `sessionID`, and, hashed as TelemetryDeck's SDKs
hash a user identifier (SHA-256 of the lowercase UUID, in lowercase hex, with the SDKs' default,
empty salt), its `clientUser`. TelemetryDeck salts and hashes it again on its server, and the
`sessionID` holds the same session in the clear, so the destination takes no salt of its own.
Nothing else identifies it: no vendor identifier, device identifier, account or trace context.
TelemetryDeck counts users by `clientUser`, so its user counts are session counts, and its retention
shows how long a session lasts. To count devices, put `VendorIdentifierKey` in the records' context
and send them through a destination that reads it, or write your own enricher and encoder. A record
with no session, from a tracker without `.sessions()`, is its own user: its `clientUser` is the hash
of its identifier, and it has no `sessionID`. A record a store recovered keeps its session.

Each signal's `type` is the event's name and its `receivedAt` the record's timestamp. Its
properties sit beside them, each keeping its JSON type. An object or array is flattened into
dotted names (`cart.size`, `tags.0`), as TelemetryDeck doesn't index nested values. The standard
context becomes TelemetryDeck's built-in parameters: `TelemetryDeck.AppInfo.version` and
`.buildNumber`, `TelemetryDeck.Device.modelName`, `.operatingSystem`, `.platform` and the system
versions, `TelemetryDeck.RunContext.locale` and `.language`, and
`TelemetryDeck.UserPreference.region`. A `Sensitive` value is never sent, whatever the record
reveals.

The encoder leaves out the same records as Traffluent's collector encoder (one the plan doesn't
describe, one whose event isn't `Encodable`, one holding a value JSON can't, and one whose timestamp
has no ISO 8601 form), and also one whose event name or parameter name holds anything but ASCII
letters, digits, `.`, `_` and `-`, for which TelemetryDeck would refuse the whole request, or that
starts with `TelemetryDeck.`, in any case, the scope TelemetryDeck reserves for its SDKs and its
server; one with a parameter named exactly as a signal's own member (`appID`, `clientUser`,
`receivedAt`, `type`, `sessionID`, `isTestMode` or `floatValue`), which it would replace in the flat
signal; one whose values flatten to one name twice; one whose timestamp is outside the years 1 to
9999; and one whose JSON is over 333,333 bytes (`oversized`), a third of TelemetryDeck's limit of
1,000,000 bytes a signal, leaving room for the escapes a re-encoder commonly adds. The destination
reports each on `dropReports` as `HTTPDropReport.skipped(_:)`.

TelemetryDeck answers 200 to any namespace and app ID, so a typo in either loses every signal
without an error: check that the first ones reach the dashboard. It doesn't remove duplicates, so
a record sent again, after a retry whose answer was lost or a store's redelivery, is counted twice.
