# Sessions and Standard Context

Stamp every event with its session and with the app, device, system, locale and network it was tracked on.

## Overview

Sessions and standard context are enrichers: nothing is added to an event until the app builds its
tracker with them.

Give these enrichers to the tracker. It runs them on its worker for every event, and every
destination sees what they set. A destination's `enriched(by:)` is for values about that
destination or the delivery, such as a region or a deployment tag, not about the event
(<doc:ChoosingDestinations>). It runs when the batch is delivered, so a record a store recovered
after a relaunch would get this run's app version and operating system, and the network at upload
time. Keep `.sessions()` on the tracker too: at a destination, the `SessionStarted` and
`SessionEnded` events it adds are left out.

### Sessions

Every event can carry the session it was tracked in (module ``/Sessions``: every platform). Nothing
is put in a session until the app adds the sessions enricher to the ones it builds its tracker with:

```swift
import Sessions

let tracker = Tracker(enrichers: [.sessions()])
tracker.track(SignedUp(plan: "pro"))  // its record's context[SessionKey.self] is the session's UUID
```

The tracker's worker sets each record's `SessionKey` to its session's identifier, through every
copy of the tracker, the environment's and the traits' included. A session goes on while each event
comes less than the timeout (30 minutes by default) after the one before it. The gap is measured
between the events' timestamps, when each was tracked. The first event after a longer gap starts a
new session. So when the app comes back from the background past the timeout, its first event, such
as `ApplicationOpened`, starts a new session, without ``/Sessions`` and ``/LifecycleTracking``
knowing about each other.

`SessionStarted` comes before each session's first event, at its time. From the second session on,
`SessionEnded(duration:)` comes before that, stamped with the time of the ended session's last
event, its duration running from the session's first event to its last. Unless the app ends it
(below), a session ends only when an event comes after the timeout, so a run's last session has no
`SessionEnded`; a destination takes its end from its last event. `kinds:` turns either event off,
or both, and every record still carries its session's key.

The identifier is a version 7 UUID: its first 48 bits are the session's start in Unix milliseconds,
which every record's timestamp sends anyway, and the rest is random, derived from nothing. It lives
in the enricher's memory only, and the next launch's tracker starts a new session with a new
identifier. A store keeps it beside each record of the session, so a record recovered after a
relaunch still carries its session, and it is deleted when the store deletes the record's bytes
(a `SegmentStore`: once its whole segment is delivered).
Traffluent keeps no identifier that links one session to another.

#### Starting a new session yourself

When your app resets an identifier of its own, the events after the reset need a new session.
Otherwise the session's identifier appears beside both the old identifier and the new one, and links
them. End the session before the reset:

```swift
tracker.track(SignedUp(plan: "pro"))  // in the current session

tracker.endSession()  // tracks SessionEnded, still beside the old identifier
await tracker.flush()  // the enricher has read the old identifier for every event so far
anonymousID.reset()
tracker.track(SignedUp(plan: "free"))  // starts a new session, beside the new identifier
```

`endSession()` takes its place among the events you track. Events tracked before it stay in the old
session, even those the worker hasn't reached yet, and the next event starts the new one. Ending a
session before any event, or twice in a row, adds no empty session.

The `flush()` is for an identifier that an enricher reads on the worker, as in
<doc:IdentifyingPeople>. An event tracked while the app waits for it, such as an automatic screen
view, starts the new session with the old identifier, which links the two after all. If that can
happen, don't read the identifier in an enricher. Set it when each event is tracked, in the task's
`ServiceContext`, or through a copy made with `enriched(by:)` that holds the value. Then no `flush()`
is needed: call `endSession()` through the old copy, and track through a new one.

A change of consent doesn't end the session, because consent is given per category and events in
other categories may still be arriving. While a category is denied its events are dropped, but they
still count as activity, so a user who opts out and back in can still be in the same session. To
separate the two periods, end the session just before the grant:

```swift
tracker.endSession()
consent.grant(.analytics)
```

#### Acting once per session

Code that tracks through the app's tracker can follow its sessions and can track an event once per
session, without an enricher of its own. An enricher given to a copy with `enriched(by:)` runs
before the tracker's enrichers, so it never sees the session they set. A feature-flag integration
that reports each flag's exposure once per session uses both:

```swift
let tracker = Tracker(enrichers: [.sessions()])

let exposures = tracker.deduplicated(within: SessionKey.self) { record in
    (record.event as? FlagExposed)?.flag
}
exposures.track(FlagExposed(flag: "new-checkout", variant: "b"))
exposures.track(FlagExposed(flag: "new-checkout", variant: "b"))  // dropped: already tracked this session

let sessions = tracker.sessions()
let following = Task {
    for await session in sessions {
        await flags.startSession(session)
    }
}
```

`deduplicated(within:by:)` returns a copy of the tracker. An event tracked through it is kept only
the first time its identity, here the flag's name, comes up in a session. The worker decides this
after every enricher has run, so a timeout that starts a new session puts the event in the new
session, and it is kept there. Only the event tracked through the copy is checked: the
`SessionStarted` and `SessionEnded` events beside it are always kept. An event with no session is
kept too, and so is one whose identity is `nil`, so other events tracked through the copy are
kept, however often they come. A dropped duplicate isn't reported, since dropping it is what the
copy is for. An exposure tracked while its consent category is denied is never collected, so it
doesn't count: tracked again after a grant, it is kept.

The copy remembers only the latest session's identities. A session that comes back after
another starts afresh, so in sessions A, B, then A again, the second A's exposures are kept once
more. On a tracker whose records interleave sessions, such as a server relaying many clients
through one tracker, the memory resets at every change, and few duplicates are dropped.

`sessions()` yields the identifier of the current session, if there is one, then each new session's
as the worker reaches the session's first event. That comes before the event reaches a destination.
Sessions from records a store recovered after a relaunch don't count. Each call makes its own
stream, and any number can be read at once. A stream ends when the tracker finishes. Make the
stream before starting the task that reads it, so that it doesn't miss a session that starts in
between.

### Standard context

Every event can carry what most analytics want beside it: the app, the device, the operating
system, the locale and the network connection (module ``/StandardContext``: every platform). Each
is an enricher of its own, so nothing is added until the app adds it:

```swift
import StandardContext

let tracker = Tracker(enrichers: [.application(), .device(), .operatingSystem(), .locale(), .network()])
tracker.track(SignedUp(plan: "pro"))  // its record's context[OperatingSystemKey.self]?.name is "iOS" on an iPhone
```

Each sets a typed key whose value is a small struct a destination reads from each record's context:

| Key | Holds |
|---|---|
| `ApplicationKey` | Bundle identifier, version and build |
| `DeviceKey` | Model identifier and form factor |
| `OperatingSystemKey` | Name and version |
| `LocaleKey` | A `Locale`, with its identifier, language and region |
| `NetworkKey` | Wi-Fi, cellular, wired Ethernet, another kind, or offline |

The app, device, system and locale are read once, as the enricher is made, never per event. The
network connection changes, so its enricher starts an `NWPathMonitor` of its own, which stops when
the last tracker holding the enricher goes away, and sets the latest connection on each event.

Off Apple platforms there is no device and no path monitor, so those enrichers set nothing. A
process there usually has no Info.plist either, so a server or tool passes its own app:

```swift
let tracker = Tracker(enrichers: [
    .application(ApplicationKey.Value(bundleIdentifier: "com.example.server", version: "1.2.0", build: "42")),
    .operatingSystem(),
])
```

### The identifier for vendor

`.vendorIdentifier()`, made on the main actor, adds the platform's `identifierForVendor` as
`VendorIdentifierKey`. The operating system owns it, gives the same one to every app of one vendor
on the device, and resets it once they are all removed. Of the identifiers Traffluent offers, it is
the only one that outlives a session. No record carries it unless the app adds the enricher, and the
app owns that decision and the user's consent to it. Traffluent never writes it to disk or makes one
up: on macOS and Linux, which have none, records carry no key. It is a `Sensitive` value, so a
destination given `redactingSensitiveValues()` never receives it (<doc:ChoosingDestinations>).
<doc:IdentifyingPeople> covers identifiers that outlive a session.
