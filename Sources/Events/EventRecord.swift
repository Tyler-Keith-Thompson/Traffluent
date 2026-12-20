public import Foundation
public import Instrumentation

/// A tracked event: the event itself, when it was tracked, where, and the context it was tracked in.
///
/// A tracker makes one record per tracked event, and a delivery hands them to its destinations
/// in batches. The event keeps its type: a destination reads its properties by casting
/// ``event`` to the event types it knows, or by opening it as `some Event`, and reads its
/// ``Sensitive`` properties through ``reveal(_:)``.
///
/// Each record has an ``id`` of its own, which a collector receiving it more than once uses to
/// keep one copy.
public struct EventRecord: Sendable, Identifiable {
    /// The record's identifier: a random (version 4) UUID drawn when the record is made. A tracker
    /// draws it when its worker accepts the tracked event, before the record is enriched, stored
    /// or delivered; a store keeps it with the record, so a redelivered record has the identifier
    /// it had when first delivered.
    ///
    /// It identifies the record, not a person: it is drawn for this record alone, never derived
    /// from the device, the user, the session or another record, and two records never share one.
    /// A collector that receives a record twice, as a redelivered record can be, keeps one copy by
    /// it.
    public let id: UUID
    /// The event that was tracked.
    public var event: any Event
    /// When the event was tracked.
    public var timestamp: Date
    /// Where in source code the event was tracked; `nil` for a destination whose delivery drops
    /// call sites (`droppingCallSite()`).
    public var sourceLocation: SourceLocation?
    /// The `ServiceContext` the event was tracked in, with what the tracker's enrichers added.
    ///
    /// Its values are read through typed `ServiceContextKey`s. Inside an active span, it holds the
    /// span's context, so a destination can join the event to the trace.
    public var context: ServiceContext
    /// Whether the record may have reached a destination before: it was handed to a delivery in an
    /// earlier run of the app, which ended before the delivery was acknowledged.
    ///
    /// A destination that must not count an event twice uses it to deduplicate. A record tracked
    /// in this run is never redelivered.
    public var isRedelivered: Bool
    /// The store keeping the record until it is delivered, and the record's place in it; `nil` for
    /// a record kept in memory only.
    ///
    /// A store sets it when it keeps the record, and `deliver(to:)` tells the store through it
    /// when the record is about to be delivered and once it has been.
    public var deliveryTag: DeliveryTag?
    /// Whether ``reveal(_:)`` gives the event's ``Sensitive`` values: `true` for the records a
    /// tracker makes, `false` once a delivery redacts them (`redactingSensitiveValues()`) and for
    /// records made with ``init(id:event:timestamp:sourceLocation:context:isRedelivered:deliveryTag:)``.
    ///
    /// Only the library sets it, so a destination given redacted records can't make them reveal.
    public package(set) var revealsSensitiveValues: Bool
    /// The leave of the consent that let the record through, which a delivery checks before each
    /// hand-over; `nil` for a record no consent gated, and in every record a destination receives.
    package var deliveryPermit: DeliveryPermit?

    /// A record of `event`, tracked at `timestamp` from `sourceLocation` in `context`, whose
    /// ``Sensitive`` values stay redacted.
    ///
    /// - Parameters:
    ///   - id: The record's identifier; a new random UUID by default. Pass one only to remake a
    ///     record read back from where it was kept.
    ///   - event: The event that was tracked.
    ///   - timestamp: When the event was tracked.
    ///   - sourceLocation: Where in source code the event was tracked, or `nil` when unknown.
    ///   - context: The context the event was tracked in; none by default.
    ///   - isRedelivered: Whether the record may have been delivered in an earlier run; `false` by
    ///     default.
    ///   - deliveryTag: Where a store keeps the record; `nil`, memory only, by default.
    public init(
        id: UUID = UUID(),
        event: any Event,
        timestamp: Date,
        sourceLocation: SourceLocation?,
        context: ServiceContext = .topLevel,
        isRedelivered: Bool = false,
        deliveryTag: DeliveryTag? = nil
    ) {
        self.id = id
        self.event = event
        self.timestamp = timestamp
        self.sourceLocation = sourceLocation
        self.context = context
        self.isRedelivered = isRedelivered
        self.deliveryTag = deliveryTag
        revealsSensitiveValues = false
    }

    /// The name the event is recorded under: its type's `Event.name`.
    public var name: String {
        type(of: event).name
    }

    /// The purpose the event is collected for: its type's `Event.consentCategory`.
    public var consentCategory: ConsentCategory {
        type(of: event).consentCategory
    }

    /// The value of `sensitive`, one of this record's event's properties, or `nil` when the
    /// record's sensitive values are redacted (``revealsSensitiveValues`` is `false`).
    ///
    /// ```swift
    /// if let signedUp = record.event as? SignedUp, let email = record.reveal(signedUp.email) {
    ///     upload(email)
    /// }
    /// ```
    ///
    /// - Parameter sensitive: A sensitive property of ``event``.
    /// - Returns: Its value, or `nil` when redacted.
    public func reveal<Value>(_ sensitive: Sensitive<Value>) -> Value? {
        revealsSensitiveValues ? sensitive.value : nil
    }
}
