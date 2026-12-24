public import AsyncQueues
public import Events

/// The user's consent, category by category, which a tracker given it applies to every event.
///
/// The app makes one where it starts, from the decisions it saved, gives it to its tracker, and
/// updates it as the user decides:
///
/// ```swift
/// let consent = Consent([.analytics: .granted])
/// let tracker = Tracker(consent: consent)
/// // Later, from the consent prompt:
/// consent.grant(.advertising)
/// ```
///
/// Each event is gated by its type's `Event.consentCategory`, by the decisions made before it was
/// tracked:
///
/// - **Granted:** delivered as any event is, written to the tracker's store first if it has one.
/// - **Undecided:** held in memory, and not written to the store, until the category is decided.
///   Granting it delivers its held events in the order they were tracked, before any event
///   tracked after the grant; denying it drops them, reported on ``dropReports``. The hold keeps
///   at most `heldRecordLimit` events across every category and tracker: when it is full, its
///   oldest is dropped to make room, reported as it happens (merged with the overflow reports
///   not yet read). Held events are lost if the app
///   ends first.
/// - **Denied:** dropped, and not collected at all, so not reported.
///
/// Records a store recovered from an earlier run are gated again as the tracker starts, as
/// consent may have changed since. One whose category is now denied is dropped, reported and
/// forgotten by the store. One whose category is undecided is held outside the bound, still kept
/// by the store, so a full hold never drops it; if the app ends first, it is gated again on the
/// next launch. One the store drops for its own byte bound while held is reported by the store
/// and still delivered if granted in this run, as a record a delivery has already read is.
///
/// A category not given a status is undecided. Withdrawing consent is a denial, and it also stops
/// the records let through while the category was granted that no destination has been handed yet:
/// those waiting to be read, in a batch, or in a busy destination's buffer. A delivery leaves them
/// out as it hands each destination its next batch, its store forgets them once every destination
/// is past them, and ``dropReports`` counts each once, however many destinations there are.
/// Granting the category again doesn't bring them back. Of a batch a destination is already
/// receiving, `HTTPDestination` leaves the denied records out of every later attempt, and still
/// sends the others. A request it has already sent can't be recalled and may arrive, and another
/// destination may finish with the whole batch.
/// Code that reads a tracker's records itself, without `deliver(to:)`, gets every record let
/// through and checks ``status(of:)`` before it sends one.
///
/// Copies share one set of decisions and one hold. A decision returns at once, from any thread:
/// it records the status, which ``status(of:)`` returns from then on, and queues the decision
/// for each tracker given the consent, whose own worker releases or drops what it held. Each
/// tracker reports its own drops.
///
/// Code that must act on a decision itself, such as a destination over a vendor's SDK that opts
/// the SDK in and out, reads ``statuses(of:)`` or ``decisions()``.
public struct Consent: Sendable {
    /// The most records a consent holds unless it is given another bound: 1,000.
    public static let defaultHeldRecordLimit = 1_000

    let gate: ConsentGate

    /// A consent with the categories in `statuses` decided, and every other undecided, holding
    /// at most ``defaultHeldRecordLimit`` records while undecided.
    ///
    /// - Parameter statuses: Each category's status as the app last saved it.
    public init(_ statuses: [ConsentCategory: ConsentStatus] = [:]) {
        gate = ConsentGate(statuses: statuses, heldRecordLimit: Consent.defaultHeldRecordLimit)
    }

    /// A consent with the categories in `statuses` decided, and every other undecided, holding
    /// at most `heldRecordLimit` records while undecided.
    ///
    /// - Parameters:
    ///   - statuses: Each category's status as the app last saved it.
    ///   - heldRecordLimit: The most records held while undecided, across every category; 0
    ///     drops every undecided event.
    /// - Throws: ``NegativeHeldRecordLimit`` when `heldRecordLimit` is negative.
    public init(_ statuses: [ConsentCategory: ConsentStatus] = [:], heldRecordLimit: Int) throws(NegativeHeldRecordLimit) {
        guard heldRecordLimit >= 0 else { throw NegativeHeldRecordLimit() }
        gate = ConsentGate(statuses: statuses, heldRecordLimit: heldRecordLimit)
    }

    /// Grants `categories`: their held events are delivered, oldest first, and later ones as they
    /// are tracked.
    ///
    /// Returns at once, from any thread: each tracker's worker delivers what it held, writing it
    /// to its store first, off the caller's thread.
    ///
    /// - Parameter categories: The categories the user consented to.
    public func grant(_ categories: ConsentCategory...) {
        gate.decide(categories, .granted)
    }

    /// Denies `categories`: their held events and those let through but not yet handed to a
    /// destination are dropped, reported on ``dropReports``, and later ones are not collected.
    ///
    /// Returns at once, from any thread: each tracker's worker drops what it held, and each
    /// delivery drops the rest as it comes to them. An `HTTPDestination` still retrying a batch
    /// sends the denied records no more, and goes on with the others; a request it has already sent
    /// isn't recalled, so it may still arrive. Any other destination finishes the batch it is
    /// receiving, unless it follows ``statuses(of:)`` to stop.
    ///
    /// - Parameter categories: The categories the user refused.
    public func deny(_ categories: ConsentCategory...) {
        gate.decide(categories, .denied)
    }

    /// The status of `category`: undecided unless given or decided.
    ///
    /// - Parameter category: The category to look up.
    /// - Returns: Its status.
    public func status(of category: ConsentCategory) -> ConsentStatus {
        gate.status(of: category)
    }

    /// A stream of `category`'s status now, then each change to it as it is decided, in order.
    ///
    /// A decision that leaves the status as it was, such as denying a denied category, yields
    /// nothing. The stream ends once every tracker given the consent has finished, or once the
    /// consent is gone; a stream made after that yields the status now, then ends, until a
    /// tracker given the consent later makes new streams follow decisions again (a stream that
    /// has ended stays ended). Read it in one task; each call makes a stream of its own, so as
    /// many tasks as want one can read the statuses at once.
    ///
    /// ```swift
    /// for await status in consent.statuses(of: .analytics) {
    ///     switch status {
    ///     case .granted: sdk.optIn()
    ///     case .denied: sdk.optOut()
    ///     case .undecided: break
    ///     }
    /// }
    /// ```
    ///
    /// A status is yielded as the decision is made, which is before the trackers' workers release
    /// or drop what they held. After a denial, a destination is handed none of the category's
    /// records, but may still be sending a batch it was already receiving; `HTTPDestination` makes
    /// no further attempt with them.
    ///
    /// - Parameter category: The category to follow.
    /// - Returns: The category's statuses, starting with the current one.
    public func statuses(of category: ConsentCategory) -> AsyncStream<ConsentStatus> {
        gate.statuses(of: category)
    }

    /// A stream of every decided category's status now, sorted by category name, then each change
    /// to any category as it is decided, in order.
    ///
    /// A decision of several categories yields one ``ConsentDecision`` for each category whose
    /// status it changes, sorted by name; one that changes nothing yields nothing. Categories that
    /// are undecided at the start aren't yielded. The stream ends as ``statuses(of:)``'s does, and
    /// each call makes a stream of its own.
    ///
    /// - Returns: The decisions, starting with those in force.
    public func decisions() -> AsyncStream<ConsentDecision> {
        gate.decisions()
    }

    /// How many streams of ``statuses(of:)`` and ``decisions()`` are open: a stream stops counting
    /// once it ends, or its reader is cancelled or lets it go.
    // Only tests read this. Removing a cancelled or released reader's stream from the gate has no
    // other effect anyone can observe (a stream nobody reads yields nowhere), so without it a leak
    // of every abandoned stream's continuation would go unnoticed.
    package var decisionStreamCount: Int {
        gate.observerCount
    }

    /// How many records are held, waiting for their category to be decided: those held in memory
    /// only and those a store recovered.
    public var heldRecordCount: Int {
        gate.heldRecordCount
    }

    /// A report of each drop of records held, recovered, or let through before a denial, in the
    /// order they happen. The last are reported as a delivery comes to them, batch by batch, so
    /// only while one runs.
    ///
    /// Reports wait until they are read. A record dropped for room is reported as it is
    /// dropped; while that report waits unread, later ones merge into it, one report counting
    /// them all across their timestamps. So the reports waiting unread hold at most one overflow
    /// report between any two others (denials and finished trackers), however many events
    /// overflow. The sequence ends once the consent is gone, with every tracker given it and
    /// every record it let through that is still undelivered, and every report has been read.
    ///
    /// One task reads the reports at a time. The first iterator to read holds them until its
    /// iteration ends or it is released; a second reader meanwhile waits its turn, logging a
    /// warning once, then reads on from the next report, so the first gets every report in order.
    /// A reader cancelled while it waits returns `nil`.
    public var dropReports: AsyncQueue<ConsentDropReport> {
        gate.dropReports
    }
}
