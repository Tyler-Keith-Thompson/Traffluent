public import Events

/// A consent category's status, as ``Consent/decisions()`` yields it: the status the category has
/// now, or the one a grant or denial changed it to.
public struct ConsentDecision: Sendable, Hashable {
    /// The category decided.
    public let category: ConsentCategory
    /// The category's status from then on.
    public let status: ConsentStatus

    /// The decision that `category` has `status`.
    ///
    /// - Parameters:
    ///   - category: The category decided.
    ///   - status: Its status from then on.
    public init(category: ConsentCategory, status: ConsentStatus) {
        self.category = category
        self.status = status
    }
}
