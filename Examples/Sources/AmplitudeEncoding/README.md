# AmplitudeEncoding

An example of an `HTTPDestination` for Amplitude, to copy into your app or server: a factory that
checks what you pass it and fills in the vendor's endpoint, an encoder for its HTTP API, its batch
limits and its errors, with tests that run `DestinationConformance` and pin the bytes the vendor
receives. It is example code, built and tested in Traffluent's `Examples` package, not a product of
the library. When the vendor's own Swift SDK runs on your platforms, prefer it, through a
`Destination` that hands each record to it (`Sources/PostHogSDKDestination`).

## Sending to Amplitude

To send to an Amplitude project, make the destination with
`HTTPDestination.amplitude(apiKey:region:plan:)` (this module). It posts to the
HTTP V2 API of the region where the project's data resides, `.us` for Amplitude's default data
center or `.eu` for its EU one. The region has no default, as events posted to the other region's
endpoint never reach the project. The destination sends no trace context in the header
fields, and splits each batch into requests of at most 10 events and 1 MB, which a project on any
Amplitude plan accepts. The API key goes in the body; like every Amplitude client's, it is public.
The factory throws `AmplitudeSetupError` for an empty key and for an Amplitude Experiment
deployment key (`client-…` or `server-…`), which isn't the project's API key. The destination
retries 429 and 5xx responses and drops a request Amplitude rejects, such as one answered with
400 or 413. A record sent again in the same run keeps its `insert_id` and `device_id`, and
Amplitude drops a repeat of both. A record a store recovers after a relaunch keeps its session,
so it goes out with the same `device_id` and `insert_id`, and Amplitude drops it if it stored it
before the app ended.

```swift
let plan = try TrackingPlan()
let amplitude = try HTTPDestination.amplitude(
    apiKey: apiKey,
    region: .us,  // or .eu, where the project's data resides
    plan: plan)
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: amplitude)
```

Each event's `device_id` is the record's session (`Enricher.sessions()`), and its `session_id` the
session's start in Unix milliseconds, so Amplitude groups the session's events. No `user_id` is
sent, nor anything else that identifies anyone: not the vendor identifier, the trace context, your
own context keys or an `ip`. Amplitude counts a user per `device_id` and bills by monthly tracked
users, so each session counts as one tracked user, and so does each record sent without a session.
The encoder fills in Amplitude's own fields for the app version, device model, operating system and
language when the standard context enrichers set them. Event names are sent as they are.

Amplitude can reject an event that has neither a `device_id` nor a `user_id`, so every event gets a
`device_id`. A record with no session is sent under its own record identifier, with no
`session_id`: an anonymous device of one event, linked to nothing. Either identifier is a UUID, well
over the 5 characters Amplitude requires.

A `Sensitive` value is never sent, whatever the record reveals. The encoder leaves out the same
records as Traffluent's collector encoder (one the plan doesn't describe, one whose event isn't
`Encodable`, one holding a value JSON can't, and one whose timestamp has no ISO 8601 form), and also
one named as one of Amplitude's own events (`[Amplitude] Start Session` and the rest of the
`[Amplitude]` names, `$identify`, `$groupidentify`), one whose timestamp has no epoch-milliseconds
form, and one too large for a request. The destination reports each on `dropReports` as
`HTTPDropReport.skipped(_:)`.
