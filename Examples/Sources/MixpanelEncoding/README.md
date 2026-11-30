# MixpanelEncoding

An example of an `HTTPDestination` for Mixpanel, to copy into your app or server: a factory that
checks what you pass it and fills in the vendor's endpoint, an encoder for its HTTP API, its batch
limits and its errors, with tests that run `DestinationConformance` and pin the bytes the vendor
receives. It is example code, built and tested in Traffluent's `Examples` package, not a product of
the library. When the vendor's own Swift SDK runs on your platforms, prefer it, through a
`Destination` that hands each record to it (`Sources/PostHogSDKDestination`).

## Sending to Mixpanel

To send to a Mixpanel project, make the destination with
`HTTPDestination.mixpanel(projectToken:region:plan:)` (this module). It posts to
the `/track` endpoint of the project's data residency: `.us` for Mixpanel's default, `.eu` or
`.india`. The region has no default, as Mixpanel ingests nothing for a project from another
residency's endpoint. The destination sends no trace context in the header fields, and splits each
batch into requests of at most 2,000 events and 2 MB.

The project token goes in each event. It is public, like every Mixpanel client's, and it is all
the destination takes. Mixpanel's import API takes the project's secret or a service account's
credentials instead; those belong on a server and must never ship in an app, so no Traffluent API
accepts them. The factory throws `MixpanelSetupError` for an empty token, and for one with a
character other than a letter or digit, which no project token has. That check matters because
Mixpanel may answer 200 to a token it doesn't know and store nothing.

The destination retries 429 and 5xx responses and drops a request Mixpanel rejects, such as one
answered with 400, 401 or 413. Its retries wait `ExponentialBackoff.mixpanel`: Mixpanel's
recommended schedule, 2 s doubling to 60 s, with full jitter, which is Traffluent's choice rather
than Mixpanel's. The destination asks for Mixpanel's verbose answer (`verbose=1`), and a 200 whose
`status` is 0, which Mixpanel answers when it finds no valid event in the request, is dropped and
reported as `HTTPDropReport.rejectedInBody(status:reason:recordIDs:)` with Mixpanel's error. A
status of 1 doesn't confirm the token or the region: a wrong region, or a token of no project, may
still be answered with 1 and nothing stored, so check the project's Live View after setting the
destination up. A record sent again in the same run keeps its `$insert_id` and `distinct_id`, and
Mixpanel counts a repeat of an event's name, `time`, `distinct_id` and `$insert_id` once. A record a
store recovers after a relaunch keeps its session, so it goes out with the same `distinct_id` and
`$insert_id`, and Mixpanel counts it once if it stored it before the app ended.

```swift
let plan = try TrackingPlan()
let mixpanel = try HTTPDestination.mixpanel(
    projectToken: projectToken,
    region: .us,  // or .eu or .india, where the project's data resides
    plan: plan)
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: mixpanel)
```

Each event's `distinct_id` is the record's session (`Enricher.sessions()`), also sent as
`$device_id`, which Mixpanel's ID merge reads as an anonymous device. No `$user_id` is sent, nor
anything else that identifies anyone: not the vendor identifier, the trace context or your own
context keys. Under Simplified ID Merge, Mixpanel shows a session's events under
`$device:<session>`, and a sessionless record's under its bare record identifier. Mixpanel counts
a user per `distinct_id`, so each session is one user in its reports,
and so is each record sent without a session; on a plan billed by monthly tracked users, each
counts as one. Every event's `ip` is `0`, as is the endpoint's query, so Mixpanel adds no location
from the request's address. The encoder fills in Mixpanel's default properties for the app
version and build, device model, Wi-Fi and operating system when the standard context enrichers
set them. Event names are sent as they are.

A record with no session, from a tracker without `.sessions()`, is sent under its own record
identifier, with no `$device_id`: an anonymous user of one event, linked to nothing. Without a
`distinct_id`, Mixpanel would attribute it to no user, or to a hash of the request's address.

A `Sensitive` value is never sent, whatever the record reveals. The encoder leaves out the same
records as Traffluent's collector encoder (one the plan doesn't describe, one whose event isn't
`Encodable`, one holding a value JSON can't, and one whose timestamp has no ISO 8601 form), and also
one whose event name starts with `$`, as Mixpanel's own events' names do (`$identify`,
`$create_alias`). It also leaves out one with a property Mixpanel reads for itself: a `$`-prefixed
one, or `token`, `time`, `distinct_id`, `ip` or `bucket`. Such a property would change how Mixpanel
ingests the event, or be replaced by the encoder's own value, so the record is reported rather than
sent without it. Rename the property, raising the event's version, to send it; the encoder logs a
notice for each such property in the plan when the destination is made. The encoder also leaves out
a record past Mixpanel's limits, which Mixpanel would drop while answering 200: one of 255
properties or more, counting the members the encoder adds, one holding an array of 255 elements or
more, and one whose property nests objects more than 3 deep. Last, the encoder leaves out a record
whose timestamp is before 1971 or has no epoch-milliseconds form, and one too large for Mixpanel.
The destination reports each on `dropReports` as `HTTPDropReport.skipped(_:)`.

Mixpanel's track API ingests only events from the last 5 days, and answers status 1 to a request
it ingests some of, so the destination doesn't send it an older record. The encoder leaves out a
record tracked more than 119 hours (5 days less an hour, for clocks that disagree) before its
batch is encoded, such as one a store kept through a long time offline, or more than an hour after,
which Mixpanel rejects too, and reports it as `HTTPDropReport.skipped(_:)`. Each request has a
deadline 119 hours after its oldest record was tracked; a request still being retried when it
passes isn't sent again, and is reported as `HTTPDropReport.deadlineExceeded(deadline:recordIDs:)`.
