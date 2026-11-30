// Property tests against a naive reference: readers of a consent's decisions, started at any
// point of any sequence of grants and denials, read what a model of a plain dictionary says they
// should: the statuses at their start, then each change, in order.

import Events
import PropertyBased
import Testing
import Trackers
import TraffluentTestSupport

@Suite("Consent: following decisions, properties", .timeLimit(.minutes(1)))
struct ConsentDecisionPropertyTests {
    static let categories: [ConsentCategory] = [.analytics, .advertising, .functional]

    /// What each reader should read, kept in a dictionary of statuses and plain arrays.
    struct Model {
        var statuses: [ConsentCategory: ConsentStatus] = [:]
        /// What each reader of one category has read so far, with its category.
        var categoryReaders: [(category: ConsentCategory, statuses: [ConsentStatus])] = []
        /// What each reader of every category has read so far.
        var allReaders: [[ConsentDecision]] = []

        mutating func startReading(_ category: ConsentCategory) {
            categoryReaders.append((category, [statuses[category, default: .undecided]]))
        }

        mutating func startReadingAll() {
            let decided = ConsentDecisionPropertyTests.categories
                .filter { statuses[$0, default: .undecided] != .undecided }
                .sorted { $0.name < $1.name }
                .map { ConsentDecision(category: $0, status: statuses[$0, default: .undecided]) }
            allReaders.append(decided)
        }

        mutating func decide(_ categories: [ConsentCategory], _ status: ConsentStatus) {
            var changed: [ConsentCategory] = []
            for category in ConsentDecisionPropertyTests.categories.sorted(by: { $0.name < $1.name }) where categories.contains(category) {
                if statuses[category, default: .undecided] != status {
                    changed.append(category)
                }
                statuses[category] = status
            }
            for index in categoryReaders.indices where changed.contains(categoryReaders[index].category) {
                categoryReaders[index].statuses.append(status)
            }
            for index in allReaders.indices {
                allReaders[index] += changed.map { ConsentDecision(category: $0, status: status) }
            }
        }
    }

    @Test("Readers started anywhere in any sequence of decisions read what a naive model says", .tags(.randomized))
    func matchesModel() async {
        // Each operation is a number from 0 to 15: 0-6 grant the one, two or three categories
        // the bits of operation % 7 + 1 name, 7-13 deny them, 14 starts a reader of one category
        // (picked by the operation's position), 15 a reader of every category.
        await propertyCheck(count: 300, input: Gen.int(in: 0 ... 15).array(of: 0 ... 30)) { operations in
            var model = Model()
            let consent = Consent()
            let tracker = Tracker(consent: consent)
            var categoryStreams: [AsyncStream<ConsentStatus>] = []
            var allStreams: [AsyncStream<ConsentDecision>] = []
            for (index, operation) in operations.enumerated() {
                switch operation {
                case 0 ... 13:
                    let bits = operation % 7 + 1
                    let named = Self.categories.indices.filter { bits & (1 << $0) != 0 }.map { Self.categories[$0] }
                    let status: ConsentStatus = operation < 7 ? .granted : .denied
                    if status == .granted {
                        consent.grant(named)
                    } else {
                        consent.deny(named)
                    }
                    model.decide(named, status)
                case 14:
                    let category = Self.categories[index % Self.categories.count]
                    categoryStreams.append(consent.statuses(of: category))
                    model.startReading(category)
                default:
                    allStreams.append(consent.decisions())
                    model.startReadingAll()
                }
            }

            await tracker.finish()
            var actualCategoryReads: [[ConsentStatus]] = []
            for stream in categoryStreams {
                actualCategoryReads.append(await stream.reduce(into: []) { $0.append($1) })
            }
            var actualAllReads: [[ConsentDecision]] = []
            for stream in allStreams {
                actualAllReads.append(await stream.reduce(into: []) { $0.append($1) })
            }

            #expect(actualCategoryReads == model.categoryReaders.map(\.statuses))
            #expect(actualAllReads == model.allReaders)
            #expect(consent.decisionStreamCount == 0)
        }
    }
}

extension Consent {
    /// Grants each of `categories`, as the variadic `grant` does.
    fileprivate func grant(_ categories: [ConsentCategory]) {
        switch categories.count {
        case 0: grant()
        case 1: grant(categories[0])
        case 2: grant(categories[0], categories[1])
        default: grant(categories[0], categories[1], categories[2])
        }
    }

    /// Denies each of `categories`, as the variadic `deny` does.
    fileprivate func deny(_ categories: [ConsentCategory]) {
        switch categories.count {
        case 0: deny()
        case 1: deny(categories[0])
        case 2: deny(categories[0], categories[1])
        default: deny(categories[0], categories[1], categories[2])
        }
    }
}
