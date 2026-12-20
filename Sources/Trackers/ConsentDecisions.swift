internal import Events

/// The decisions made so far: each category's status, and how often it was denied.
///
/// A consent keeps one, and each tracker's worker another that changes only as the worker reaches
/// each decision, so the two agree once it has reached them all.
struct ConsentDecisions: Sendable {
    private(set) var statuses: [ConsentCategory: ConsentStatus]
    /// How many times each category was denied; one never denied is absent.
    private(set) var denialCounts: [ConsentCategory: Int] = [:]

    init(statuses: [ConsentCategory: ConsentStatus] = [:]) {
        self.statuses = statuses
    }

    func status(of category: ConsentCategory) -> ConsentStatus {
        statuses[category, default: .undecided]
    }

    /// Sets each of `categories` to `status`, counting a denial.
    mutating func decide(_ categories: Set<ConsentCategory>, _ status: ConsentStatus) {
        for category in categories {
            statuses[category] = status
            if status == .denied {
                denialCounts[category, default: 0] += 1
            }
        }
    }
}
