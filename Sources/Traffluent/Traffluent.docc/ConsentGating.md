# Consent Gating

Deliver an event only once the user grants the purpose it is collected for.

## Overview

Each event type names the purpose it is collected for, its `consentCategory`, which is `.analytics`
unless its `@Event(consent:)` says otherwise. Give the tracker a `Consent`, which the app updates as the user
decides, and an event reaches a destination only once its category is granted:

```swift
@Event(consent: .advertising)
struct AdClicked {
    var campaign: String
}

let consent = Consent([.analytics: .granted])
let tracker = Tracker(consent: consent)
let delivery = tracker.records.batch().deliver(
    to: ConsoleDestination(),
    ConsoleDestination().accepting(.advertising)
)
tracker.track(SignedUp(plan: "pro"))          // delivered: analytics is granted
tracker.track(AdClicked(campaign: "spring"))  // held: advertising is undecided
consent.grant(.advertising)                   // delivers the held AdClicked
```

A tracker given no consent delivers every event.

### Undecided, granted and denied

A category is undecided until the app grants or denies it. While it is undecided, its events are
held in memory, not written to a store, up to `heldRecordLimit` records (1,000 by default) across
every category, the oldest dropped first when the hold is full. Granting delivers them in the order
they were tracked, before anything tracked after the grant. Denying drops them. Events tracked while
their category is denied are never collected.

`grant` and `deny` return at once: they record the decision, and the tracker's worker releases or
drops what it held. Every drop of a record that was held, kept or let through is reported on
`consent.dropReports` as a `ConsentDropReport` as it happens, so none is lost silently. Held
records are lost if the app ends first.

### Withdrawing consent

When a user opts out, deny the category. Events tracked while it was granted may still be waiting
to go out, in a batch or behind a busy destination, and the denial stops those too:

```swift
let consent = Consent([.analytics: .granted, .advertising: .granted])
let tracker = Tracker(consent: consent)
let destination = InMemoryDestination()
tracker.track(SignedUp(plan: "pro"))
tracker.track(AdClicked(campaign: "spring"))
consent.deny(.advertising)  // the user opts out before anything is sent
await tracker.finish()
try await tracker.records.batch().deliver(to: destination).execute()
// destination received the SignedUp, and not the AdClicked
```

The delivery checks each record as it hands a batch to a destination. It leaves out the ones
denied since they were let through, has the store forget them, and reports each once on
`consent.dropReports`, however many destinations there are. Granting the category again doesn't
bring them back.

An `HTTPDestination` may be retrying an upload when the user opts out, because the network is down
or the server is busy. It checks again before each attempt and leaves the denied records out. Records
in the batch whose category is still granted are sent without them. If none are left, nothing more is
sent. The dropped records are forgotten by the store and reported like the others.

A request that has already been sent can't be recalled, so its records may arrive even though the
user has since opted out. A record that arrived in an attempt whose answer was lost is still
reported as dropped if it is denied before the next one.

Other destinations finish the batch they are receiving. One of your own that retries can follow
`consent.statuses(of:)`, below, and stop by itself. Code that reads `tracker.records` itself, without
`deliver(to:)`, gets every record let through and has to check `consent.status(of:)` before it sends
one.

Records that a store recovered from an earlier run are gated again as the tracker starts. They are
held outside the bound, since the store still keeps them, and the store forgets each one that is
denied.

### Destinations

A destination receives every category the consent lets through, unless `accepting(_:)` narrows it
to the categories it serves, as the second destination above takes only advertising.

### Following decisions

Code that has to act on a decision itself, such as a destination over a vendor's SDK that opts the
SDK in and out, reads the decisions as the app makes them. `consent.statuses(of:)` yields a
category's status now, then each change to it:

```swift
let consent = Consent([.analytics: .granted])
let tracker = Tracker(consent: consent)
let analytics = consent.statuses(of: .analytics)  // granted, then each change
let following = Task {
    var read: [ConsentStatus] = []
    for await status in analytics {
        read.append(status)
    }
    return read
}
consent.deny(.analytics)                           // the task reads denied
```

`consent.decisions()` does the same for every category, yielding a `ConsentDecision` for each
category a decision changes. A decision that changes nothing, such as denying a category already
denied, yields nothing. Each call makes a stream of its own, so any number of tasks can follow one
consent. The streams end once every tracker given the consent has finished, which ends the task
above with `[.granted, .denied]`.

A status is yielded as the app decides, before the tracker's worker has released or dropped what
it held. After a denial, a destination is handed none of the category's records, though it may
still be sending a batch it was already receiving (see "Withdrawing consent" above).
