# Writing a Vendor Destination

Send events to an analytics vendor: through the vendor's own SDK when it has one, and through its HTTP API from a module of your own when it doesn't.

## Overview

A vendor destination is a `Destination` that sends each record to one vendor. How it sends depends
on the vendor: through the vendor's own SDK when it has one for your platforms, and through the
vendor's HTTP API when it doesn't.

## A vendor with an SDK

When the vendor ships a Swift SDK for your platforms, use that SDK. Keep it in your app, set it up
as its documentation says, and write a `Destination` that hands each record to it: one call of the
SDK's own track or capture method per record, under the record's name, with its properties read
through your `TrackingPlan` (`PropertyReader`, module `PropertyJSON`). Traffluent still does the
typing, consent, sampling, enrichment and storage before the records reach the SDK, and the SDK
does the upload.

The [PostHog example](https://github.com/Tyler-Keith-Thompson/Traffluent/blob/main/Examples/Sources/PostHogSDKDestination/PostHogDestination.swift)
is such a destination over posthog-ios, in a few dozen lines. It shows the three things that take
a decision:

- **Identity.** Pass the record's `pseudonymousIdentity` (its session, or the record when it has
  none) as the SDK's user or device identifier, so the SDK doesn't attribute events to an
  identifier of its own that outlives the session (<doc:IdentifyingPeople>).
- **Consent.** Set the SDK up opted out, and give the destination the tracker's `Consent` and the
  category it serves. It opts the SDK in or out for that category's status when it is made, then
  follows `consent.statuses(of:)` in a task of its own, opting the SDK out when the user
  withdraws consent and in again when they grant it (<doc:ConsentGating#Following-decisions>).
- **Upload.** `receive(_:)` should return once the batch is somewhere it won't be lost. An SDK that
  queues each event on disk as it's tracked is such a place, so the destination returns once the
  batch is captured and leaves the upload to the SDK's own timer. Its `finish()`, which the
  delivery calls once after the last batch when the tracker finishes, asks the SDK to upload, so
  that last batch goes out without waiting for the timer.

The SDK stays in your app's package; Traffluent never depends on it.

## A vendor without one

For a vendor with no Swift SDK, or none for your platforms, or for a server on Linux, write the
destination against the vendor's public HTTP API, so nothing of the vendor's is linked. Such a
destination is an `HTTPDestination` with an encoder that writes the vendor's ingestion format.
`HTTPDestination` already does the batching, retries, drop reports and trace context, so the vendor
module adds three things:

- an encoder, a `BatchEncoder` that writes each record as the vendor's JSON and splits a batch to
  the vendor's limits;
- a factory on `HTTPDestination` that checks what the adopter passes and fills in the endpoint, the
  encoder and the limits, so setup is one call;
- tests that run `DestinationTesting`'s conformance checks and compare its requests with recorded
  fixtures.

Traffluent's `Examples` package holds nine encodings built this way, each a full example to copy:
the [PostHog one](https://github.com/Tyler-Keith-Thompson/Traffluent/tree/main/Examples/Sources/PostHogEncoding)
among them, and the others <doc:ChoosingDestinations#Vendors> lists. ``/GoogleAnalyticsEncoding``,
which ships with Traffluent, is built the same way.

### The module

Make the module depend on `HTTPDestinations`, `PropertyJSON`, `JSONValues` and `TrackingPlans`,
and on swift-distributed-tracing's `Instrumentation` for `NoOpInstrument`. Its tests depend on
`DestinationTesting` as well. `PropertyJSON` holds the vendor-neutral pieces an encoder is built
from, `JSONValues` the `JSON` value it writes, and `TrackingPlans` the app's `TrackingPlan`, which
the encoder reads properties through. `DestinationTesting` imports Swift Testing, so it goes in
test targets only.

```swift
.target(name: "AcmeEncoding", dependencies: [
    .product(name: "HTTPDestinations", package: "Traffluent"),
    .product(name: "PropertyJSON", package: "Traffluent"),
    .product(name: "JSONValues", package: "Traffluent"),
    .product(name: "TrackingPlans", package: "Traffluent"),
    .product(name: "Instrumentation", package: "swift-distributed-tracing"),
]),
.testTarget(name: "AcmeEncodingTests", dependencies: [
    "AcmeEncoding",
    .product(name: "DestinationTesting", package: "Traffluent"),
], resources: [.copy("Fixtures")]),
```

### The encoder

The examples here are for Acme, a made-up vendor whose API takes
`{"api_key": …, "events": [{"event", "user_id", "insert_id", "time", "properties", "context"}]}`
and allows at most 500 events and 1,000,000 bytes a request, and 32,000 bytes an event.
`PropertyJSON` supplies each piece of such a record:

- `PropertyReader` reads an event's properties through its schema in the app's `TrackingPlan`,
  leaving out `Sensitive` values unless you ask for them and the record reveals them.
- `EventRecord.standardContext` is the app, device, locale, network and operating system as JSON,
  and `flattened(separator:)` turns it into the one level of dotted keys most vendors take.
- `Date.iso8601Timestamp` and `Date.millisecondsSince1970()` are the two timestamp formats vendors
  ask for.
- `EventRecord.pseudonymousIdentity` is who the event is about: the record's session, or the record
  itself when it has none, and never a person (<doc:IdentifyingPeople>). `deduplicationID` is the
  identifier a vendor drops repeats by, which a redelivered record keeps.
- `BatchLimit.requests(for:in:encoding:oversized:)` splits a batch into requests of a
  `JSONEnvelope` within the vendor's limits, and leaves out a record that fits in none of them.

```swift
/// Why the Acme encoder left a record out.
enum AcmeEncodingError: Error, Hashable {
    case unreadable(PropertyReadingError)
    case contextKeyCollision(key: String)
    case unrepresentableTimestamp
    case oversized(byteCount: Int)
}

struct AcmeBatchEncoder: BatchEncoder {
    /// Acme's limits on one request.
    static let batchLimit = (try? BatchLimit(maximumRecordCount: 500, maximumByteCount: 1_000_000, maximumRecordByteCount: 32_000)) ?? .unlimited

    typealias Failure = AcmeEncodingError

    private let reader: PropertyReader
    private let envelope: JSONEnvelope

    init(apiKey: String, plan: TrackingPlan) {
        reader = PropertyReader(plan: plan)
        envelope = JSONEnvelope(["api_key": .string(apiKey)], arrayMember: "events")
    }

    func requests(for batch: [EventRecord]) -> BatchRequests<AcmeEncodingError> {
        Self.batchLimit.requests(for: batch, in: envelope) { record throws(AcmeEncodingError) in
            try json(of: record)
        } oversized: { byteCount in
            .oversized(byteCount: byteCount)
        }
    }

    private func json(of record: EventRecord) throws(AcmeEncodingError) -> JSON {
        let properties: [String: JSON]
        do {
            properties = try reader.properties(of: record, includingSensitiveValues: false)
        } catch {
            throw .unreadable(error)
        }
        let context: [String: JSON]
        do {
            context = try record.standardContext.flattened()
        } catch {
            throw .contextKeyCollision(key: error.key)
        }
        let time: Int64
        do {
            time = try record.timestamp.millisecondsSince1970()
        } catch {
            throw .unrepresentableTimestamp
        }
        return .object([
            "event": .string(record.name),
            "user_id": .string(record.pseudonymousIdentity.uuid.uuidString.lowercased()),
            "insert_id": .string(record.deduplicationID),
            "time": .integer(time),
            "properties": .object(properties),
            "context": .object(context),
        ])
    }
}
```

A `BatchEncoder` implements `requests(for:)` and declares `transientStatuses` and `outcome(of:for:)` (below), and
`Failure` names the reason a record is left out, as `requests(for:)` doesn't throw. `HTTPDestination` sends the requests in order, and
reports each record left out as `HTTPDropReport.skipped(_:)`. Pass `includingSensitiveValues: true` only if the
vendor's terms allow the values, and then only through a factory the adopter opts in with.

If the vendor misdates or ignores an event past some age but still answers 2xx, pass an age a
little short of it to `limit.requests(for:in:maximumAge:encoding:oversized:)`, which throws
`NegativeMaximumAge` for one below zero. The spare time covers a request's trip to the vendor and
clocks that disagree. Each request then has a deadline that long after its oldest record was
tracked, and `HTTPDestination` drops a request still being retried by then, all of its records, and
reports it as `HTTPDropReport.deadlineExceeded(deadline:recordIDs:)`, rather than send records the
vendor would store wrongly. Have the factory pass its `now:` to both the encoder and the
destination, so one clock decides what is encoded and what is sent.

`HTTPDestination` retries no response, a 5xx, 408 and 429, and drops a request answered with any
other status. Every encoder declares `transientStatuses`, as there is no default: `[]` when the
vendor answers only those to a request worth sending again. If it answers some other failure for
one, list that status, and `HTTPDestination` retries it too. A `TransientStatus` is a client or server error (4xx or 5xx); any other status throws
`InvalidTransientStatus`, as a 2xx is read by `outcome(of:for:)` instead (below):

```swift
extension AcmeBatchEncoder {
    /// Acme answers 425 Too Early while a new region starts up, and takes the request later.
    static let transientStatuses: Set<TransientStatus> = (try? TransientStatus(425)).map { [$0] } ?? []
}
```

The set belongs to the encoder's type, so every destination made with that encoder retries those
statuses, whether it comes from the factory or not. The conformance checks read it too. An encoder
that wraps another, to filter or rename records, forwards the inner encoder's set
(`static var transientStatuses: Set<TransientStatus> { Inner.transientStatuses }`), or the
vendor's retries are lost.

Every encoder implements `outcome(of:for:)` too, which is called for every 2xx answer, with its status
and body. Return `.delivered` when the vendor documents no 2xx that means "not stored". If the
vendor answers 200 and says in the body that it stored nothing, read that answer: return `.rejected(reason:)` for
one that will never be stored, which `HTTPDestination` drops and reports as
`HTTPDropReport.rejectedInBody(status:reason:recordIDs:)`, and `.transient(reason:)` for one worth
sending again, which it retries like a 5xx. Return `.delivered` for a body you can't read, an
empty one included, as a proxy or a changed API might answer; otherwise the request would be
resent or dropped for an answer the vendor never documented. Cite the documentation the answer
comes from in a comment:

```swift
extension AcmeBatchEncoder {
    private struct Answer: Decodable {
        let accepted: Bool
        let error: String?
    }

    // Acme's ingestion reference answers 200 with {"accepted": false, "error": "..."} for an
    // unknown API key, and {"accepted": true} for a request it stored.
    static func outcome(of response: HTTPTransportResponse, for request: EncodedRequest) -> ResponseOutcome {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: response.body), !answer.accepted else {
            return .delivered
        }
        return .rejected(reason: answer.error ?? "Acme accepted none of the request")
    }
}
```

An encoder that wraps another forwards its `outcome(of:for:)` the same way
(`static func outcome(of response: HTTPTransportResponse, for request: EncodedRequest) -> ResponseOutcome { Inner.outcome(of: response, for: request) }`).
It forwards `didReceive(_:for:)` to the encoder it wraps too, or the wrapped encoder never takes
note of an answer, such as a vendor's notice logged once per destination:

```swift
/// Sends what Acme's encoder sends, leaving out the records `isSent` refuses.
struct FilteredAcmeEncoder: BatchEncoder {
    typealias Failure = AcmeEncodingError

    static var transientStatuses: Set<TransientStatus> { AcmeBatchEncoder.transientStatuses }

    let inner: AcmeBatchEncoder
    let isSent: @Sendable (EventRecord) -> Bool

    static func outcome(of response: HTTPTransportResponse, for request: EncodedRequest) -> ResponseOutcome {
        AcmeBatchEncoder.outcome(of: response, for: request)
    }

    func didReceive(_ response: HTTPTransportResponse, for request: EncodedRequest) {
        inner.didReceive(response, for: request)
    }

    func requests(for batch: [EventRecord]) -> BatchRequests<AcmeEncodingError> {
        let sent = batch.filter(isSent)
        guard !sent.isEmpty else { return BatchRequests(requests: [], skippedRecords: []) }
        return inner.requests(for: sent)
    }
}
```

### The factory

The factory is a static method on `HTTPDestination` constrained to the encoder, so adopters write
`try HTTPDestination.acme(...)`. It throws a typed error for input the vendor would refuse, so a
mistake shows up at launch, not later as a stream of rejected requests. It also takes a transport
and a backoff, which the conformance checks need. It passes `NoOpInstrument()`, so no request
carries the app's trace context to the vendor, whatever tracer the app bootstraps.

```swift
/// Why the Acme factory couldn't make a destination.
enum AcmeSetupError: Error, Hashable {
    case emptyAPIKey
    case invalidHost
}

extension HTTPDestination where Encoding == AcmeBatchEncoder {
    static func acme(
        apiKey: String,
        host: URL,
        plan: TrackingPlan,
        transport: Transport,
        backoff: ExponentialBackoff = ExponentialBackoff()
    ) throws(AcmeSetupError) -> HTTPDestination<Transport, AcmeBatchEncoder> {
        guard !apiKey.isEmpty else { throw .emptyAPIKey }
        guard host.scheme == "https", host.host() != nil else { throw .invalidHost }
        return HTTPDestination(
            endpoint: host.appending(path: "v1/events"),
            // Acme doesn't read a trace context, so the app's traces aren't sent to it.
            instrument: NoOpInstrument(),
            transport: transport,
            encoder: AcmeBatchEncoder(apiKey: apiKey, plan: plan),
            backoff: backoff)
    }
}
```

Offer an overload without `transport:` that passes `URLSessionTransport()`, as Google Analytics's
does, so an app needn't name one.

### The conformance checks

`DestinationConformance` runs the checks every vendor destination must pass. Give it the vendor's
limit and a closure that calls the factory with the setup's plan, transport and backoff:

- ``/DestinationTesting/ConformanceCheck/sensitiveValuesRedacted``: no `Sensitive` value is sent
  without the adopter's opt-in.
- ``/DestinationTesting/ConformanceCheck/consentHolds``: behind consent and `accepting(_:)`, the
  destination sends exactly the records it is handed.
- ``/DestinationTesting/ConformanceCheck/oversizedRecordSkipped``: a record over the limit is
  skipped and reported.
- ``/DestinationTesting/ConformanceCheck/transientFailuresRetried`` and
  ``/DestinationTesting/ConformanceCheck/rejectionsDropped``: failures are retried or dropped as
  `HTTPDestination` classifies them, the encoder's `transientStatuses` among the retried ones.
- ``/DestinationTesting/ConformanceCheck/unreadableSuccessDelivered``: a 2xx whose body the
  encoder can't read, an empty one included, counts as delivered: sent once, nothing reported.
- ``/DestinationTesting/ConformanceCheck/traceContextWithheld``: no request carries a trace context,
  even while a tracer is active.

`expectRequests(of:plan:matchFixture:withExtension:subdirectory:in:sourceLocation:)` compares the
requests a hand-worked batch makes with a fixture in the test target's resources, byte for byte.
When the fixture is missing, the issue it records holds the requests, so you can check them by hand
against the vendor's documentation and save them as the fixture.

```swift
@Test(arguments: ConformanceCheck.allCases)
func acmeConformance(check: ConformanceCheck) async throws {
    let host = try #require(URL(string: "https://acme.example.com"))
    let conformance = DestinationConformance(limit: AcmeBatchEncoder.batchLimit) { setup in
        try HTTPDestination.acme(apiKey: "test-key", host: host, plan: setup.plan, transport: setup.transport, backoff: setup.backoff)
    }
    try await conformance.expect(check)
}
```

Each check records a Swift Testing issue for each rule the destination breaks. The kit is a
shared assertion on purpose, so every vendor module runs the same checks. Every check's records are
tracked at `setup.timestamp`; if your encoder leaves out records older than the vendor takes, give
it that as the time it encodes at, as `GoogleAnalyticsEncoding`'s tests do.
