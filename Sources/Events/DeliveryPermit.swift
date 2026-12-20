package import Foundation

/// A consent's leave to deliver a record: the consent, and how often the record's category had
/// been denied when the consent let the record through.
///
/// A tracker stamps it on each record its consent lets through, and a delivery checks it right
/// before it hands the record to a destination: any denial of the category since revokes it, even
/// one followed by a grant.
// A count of denials rather than the category's status: a denial soon followed by a grant would
// otherwise let out what it should have stopped, or not, by whether a destination was busy.
package struct DeliveryPermit: Sendable {
    /// The consent that let the record through.
    package let gate: any DeliveryGate
    /// How many times the record's category had been denied when it was let through.
    package let denialCount: Int

    /// The permit `gate` gives a record whose category it has denied `denialCount` times.
    package init(gate: any DeliveryGate, denialCount: Int) {
        self.gate = gate
        self.denialCount = denialCount
    }
}

/// What lets records through to a delivery and may withdraw them until they are handed to a
/// destination: a consent, as a delivery sees it.
// Here, between the two modules, because neither imports the other: a tracker's consent conforms
// in Trackers, and Destinations checks it.
package protocol DeliveryGate: AnyObject, Sendable {
    /// How many times each category has been denied; one never denied is absent.
    var denialCounts: [ConsentCategory: Int] { get }

    /// Reports records dropped because their permits were revoked, each by its category and the
    /// time it was tracked.
    func reportDenied(_ records: [(category: ConsentCategory, timestamp: Date)])
}
