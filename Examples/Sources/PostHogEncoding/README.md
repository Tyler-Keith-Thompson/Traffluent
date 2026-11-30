# PostHogEncoding

An example of an `HTTPDestination` for PostHog, to copy into your app or server: a factory that
checks what you pass it and fills in the vendor's endpoint, an encoder for its HTTP API, its batch
limits and its errors, with tests that run `DestinationConformance` and pin the bytes the vendor
receives. It is example code, built and tested in Traffluent's `Examples` package, not a product of
the library. When the vendor's own Swift SDK runs on your platforms, prefer it, through a
`Destination` that hands each record to it (`Sources/PostHogSDKDestination`).

## Sending to PostHog

To send to PostHog, Cloud or self-hosted, make the destination with
`HTTPDestination.postHog(projectToken:host:plan:)` (this module). It posts to the
host's `/batch/`, sends no trace context in the header fields, and splits each batch to PostHog's
request and event sizes. The project token goes in the body; it is public, like every PostHog
client's, so no header is needed. The factory throws `PostHogSetupError` for an empty token, a
personal API key (`phx_…`), which must never ship in an app, and a host that isn't a plain `https`
URL. The destination retries and reports drops as it does for any server, and a record sent again
keeps its `uuid`. A batch with no record the encoder can write, an empty one included, makes no
request.

```swift
let plan = try TrackingPlan()
let postHog = try HTTPDestination.postHog(
    projectToken: projectToken,
    host: postHogHost,  // https://us.i.posthog.com, https://eu.i.posthog.com or your own
    plan: plan)
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: postHog)
```

Each event's `distinct_id` is the record's session (`Enricher.sessions()`), also sent as
`$session_id` so PostHog's session and web analytics group the events, and nothing else identifies
anyone. Events are sent as anonymous (`$process_person_profile: false`), and the vendor identifier,
trace context and your own context keys aren't sent. PostHog counts a person per `distinct_id`, so
its unique users are sessions. The encoder adds PostHog's own properties for the app, device,
operating system, locale and network when the standard context enrichers set them. Event names are
sent as they are.

PostHog rejects a whole batch with 400 when one of its events has no `distinct_id`, so every event
gets one. A record with no session, from a tracker without `.sessions()`, is sent under its own
record identifier: an anonymous person of one event, linked to nothing. A record a store recovers
after a relaunch keeps its session, so it goes out under the `distinct_id` of its first send.

PostHog records the address each request comes from as `$ip`, unless the project discards client IP
data, and its GeoIP transformation adds a location even when it does. The encoder sends
`$geoip_disable: true` on every event, so PostHog adds no location; choose whether to keep `$ip` in
the project's settings.

A `Sensitive` value is never sent, whatever the record reveals, so a value meant for PostHog isn't
`Sensitive`. Properties whose names PostHog reads as settings or identity (`$`-prefixed ones, which
only a hand-written `Encodable` conformance can write, and `distinct_id`) are left out and
logged. Like the collector's encoder, it leaves out a record the plan doesn't describe, one that
isn't `Encodable`, one holding a value JSON can't and one whose timestamp has no ISO 8601 form,
and also one whose event name starts with `$`, as PostHog keeps those names for its own events,
and one too large for PostHog's event limit.
It logs each at error level, and the destination reports each on `dropReports` as
`HTTPDropReport.skipped(_:)`.
