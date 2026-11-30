# MatomoEncoding

An example of an `HTTPDestination` for Matomo, to copy into your app or server: a factory that
checks what you pass it and fills in the vendor's endpoint, an encoder for its HTTP API, its batch
limits and its errors, with tests that run `DestinationConformance` and pin the bytes the vendor
receives. It is example code, built and tested in Traffluent's `Examples` package, not a product of
the library. When the vendor's own Swift SDK runs on your platforms, prefer it, through a
`Destination` that hands each record to it (`Sources/PostHogSDKDestination`).

## Sending to Matomo

To send to a Matomo installation, make the destination with
`HTTPDestination.matomo(url:siteID:dimensions:category:plan:)` (this module). It
posts bulk tracking requests to `matomo.php` under the URL Matomo is installed at, sends no trace
context in the header fields, and splits each batch into requests of at most 20 records, as
Matomo's iOS SDK sends them, and 1,000,000 bytes, under nginx's default limit on a body, as Matomo
documents none. Matomo needs no key to track, so the destination builds on every platform. The
factory throws for a URL that isn't `https`, has no host, holds a user name, query or fragment, or
already ends in a `.php` file such as `matomo.php`; for a site ID below 1; for a category that is
empty or longer than Matomo stores; and for dimensions that break a rule.

```swift
let plan = try TrackingPlan()
let matomo = try HTTPDestination.matomo(
    url: url,  // where Matomo is installed: https://analytics.example.com
    siteID: 3,  // the app's site in Matomo
    dimensions: ["plan": 1],  // custom dimensions made in Matomo
    category: "Shop",  // each event's category
    plan: plan)
let tracker = Tracker(enrichers: [.sessions()])
let delivery = tracker.records.batch().deliver(to: matomo)
```

Each record is a Matomo event. Its category, `e_c`, is the one you pass, such as your app's name,
and its action, `e_a`, is the event's name, so Matomo's Event Actions report lists your events; no
event name or value is sent. Matomo numbers each site's custom dimensions as you make them, so
`dimensions` maps your plan's property names to their IDs. A mapped property's value is sent as
`dimension<ID>`, a string as it is and anything else as its JSON. A `Sensitive` property is never
sent, so the factory throws for one that is mapped. A property with no dimension is
left out of every request, and the destination logs a notice for each event that has one, once,
when it is made. `MatomoDimensions.unmappedProperties(in:)` lists them for a test. Make the
dimensions with the Action scope, so each event keeps its own value.

The record's session (`Enricher.sessions()`) is its visitor: `_id` is the session's last 64 bits, in
16 hexadecimal digits, and nothing else identifies it, no `uid`, `cid` or device identifier. So
Matomo's visitors are sessions. A record with no session, from a tracker without `.sessions()`, is
its own visitor, by its identifier's last 64 bits; a record a store recovered keeps its session. A
session is one visit while the sessions enricher's timeout is no longer than Matomo's visit length,
30 minutes by default. Matomo may still fold a session's first event into another visit from the
same IP address and User-Agent within 30 minutes, an earlier session's or someone else's on the same
network, unless `trust_visitors_cookies = 1` is set in its `config.ini.php`. Matomo records the IP
address of each request; whether it masks it and what it uses it for are its privacy settings, which
no app can override without a token.

The destination never sends a `token_auth`: a token is a secret, and an app holds none. Without one,
Matomo takes an event's time only when it is less than a day old, and answers 200 while storing
nothing for an older one. So the encoder leaves out a record tracked more than 23 hours before or
after the batch is encoded, the hour to spare for a queue on the server and clocks that disagree,
and reports it as `timestampOutsideWindow`: a record a store kept offline for longer, or that waited
that long in the buffer. A request is encoded once and retried as it is, so each request's deadline
is 23 hours after its oldest record was tracked: one still failing by then isn't sent again, which
Matomo would answer with 200 while storing nothing. The whole request is dropped, its younger
records too, and reported as `HTTPDropReport.deadlineExceeded(deadline:recordIDs:)`. A clock that
reads NaN or infinite has every record reported. To keep older records, send them to a server of
yours that forwards to Matomo with a token.

The encoder leaves out the same records as Traffluent's collector encoder (one the plan doesn't
describe, one whose event isn't `Encodable`, one holding a value JSON can't, and one whose timestamp
has no ISO 8601 form), and also one whose event name is empty once trimmed or longer than the 4,096
characters Matomo stores; one whose time is outside the 23 hours; one with a dimension's value over
the 250 characters Matomo keeps, counted as Matomo stores it, with `&` and the other characters HTML
escapes as their entities; and one too large for a request (`oversized`). The destination reports
each on `dropReports` as `HTTPDropReport.skipped(_:)`.

Matomo answers 200 to any bulk request it can read, with how many tracking requests it tracked
and how many it refused as invalid. When it refused every one, as for a site ID of no site, the
destination drops the request and reports it as `HTTPDropReport.rejectedInBody`. When it tracked
some and refused others, its answer doesn't say which without a token, so the request counts as
delivered and the destination logs a notice. When the counts fall short of the request, Matomo
skipped some, as after a database lock wait timeout, and the destination sends the request again
until its 23-hour deadline. A server with the QueuedTracking plugin's queue turned on answers
every bulk request with an image, so the request counts as delivered, and the server later drops
the invalid tracking requests without reporting them: there, check the site ID before you ship.
Check that the first events reach the site's Visits Log. It doesn't remove duplicates, so
a record sent again, after a retry whose answer was lost or a store's redelivery, is counted twice.
