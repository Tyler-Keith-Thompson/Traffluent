package import Foundation

/// A session an enricher ended because `Tracker.endSession()` asked it to.
// In Events, beside `Enricher`, because the tracker's worker reads what the sessions enricher
// (module Sessions) returns, and Trackers doesn't depend on Sessions.
package struct EndedSession: Sendable {
    /// The identifier the session's records carry as their ``SessionKey``.
    package let id: UUID
    /// The record that marks the end, for the tracker to deliver; `nil` when none is tracked.
    package let record: EventRecord?

    /// The session `id`, whose end `record` marks, if anything does.
    package init(id: UUID, record: EventRecord?) {
        self.id = id
        self.record = record
    }
}
