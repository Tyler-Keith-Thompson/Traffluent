internal import Events
internal import Foundation

/// How many records were dropped, and the range of times they were tracked in.
struct DroppedRecords: Sendable {
    var count = 0
    /// The range of the times that are numbers, or `nil` while there is none.
    private var times: ClosedRange<Date>?

    /// The range the records were tracked in, or `nil` while none was dropped. It leaves out a NaN
    /// time (a caller's clock), and is the epoch when every time was one, as a batch's is.
    var timestamps: ClosedRange<Date>? {
        guard count > 0 else { return nil }
        return times ?? Date(timeIntervalSince1970: 0) ... Date(timeIntervalSince1970: 0)
    }

    mutating func add(_ record: EventRecord) {
        add(trackedAt: record.timestamp)
    }

    mutating func add(trackedAt timestamp: Date) {
        count += 1
        // NaN compares false both ways, so a range bounded by one traps.
        guard !timestamp.timeIntervalSince1970.isNaN else { return }
        // min and max rather than first and last: a tracker's clock is the caller's, and needn't
        // move forwards.
        times = times.map { min($0.lowerBound, timestamp) ... max($0.upperBound, timestamp) }
            ?? timestamp ... timestamp
    }
}

/// Records dropped for a denial, by category, in the order each category first appeared.
struct DroppedRecordsByCategory: Sendable {
    private var categories: [ConsentCategory] = []
    private var dropped: [ConsentCategory: DroppedRecords] = [:]

    mutating func add(_ record: EventRecord) {
        add(record.consentCategory, trackedAt: record.timestamp)
    }

    mutating func add(_ category: ConsentCategory, trackedAt timestamp: Date) {
        if dropped[category] == nil {
            categories.append(category)
        }
        dropped[category, default: DroppedRecords()].add(trackedAt: timestamp)
    }

    /// A ``ConsentDropReport/denied(category:recordCount:timestamps:)`` per category.
    var reports: [ConsentDropReport] {
        categories.compactMap { category in
            guard let records = dropped[category], let timestamps = records.timestamps else { return nil }
            return .denied(category: category, recordCount: records.count, timestamps: timestamps)
        }
    }
}
