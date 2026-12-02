// Consent's gate against a model of plain arrays: two trackers share one consent, and a sequence
// of choices tracks events of three categories on either, grants or denies a category, or
// finishes a tracker. After every operation both trackers' workers are flushed; then the consent
// holds as many records as the model, and the reports since the last operation are the model's
// (in any order across the two trackers, whose workers run at once). At the end each tracker's
// records are the model's, in order, and once the consent is gone no report is left over. Each
// event is its number, tracked that many seconds after 1970, and the hold's bound is small, so
// overflows and ties are common.
//
// Readers of the consent's decisions follow along: one per category and one of every category
// from the start, read to their end once both trackers have finished, must have read the model's
// statuses (the one at the start, then each change, never a decision that changes nothing), and a
// reader started mid-run reads the model's status first, or only that once both trackers have
// finished.
//
// Each track also has a session (or none) in its context and goes through the tracker itself, its
// copy deduplicated within the session by a flag (0 for no identity), or a copy of that copy, which
// shares its memory. The model keeps a flag's first event within each run of one session, judging
// neither an event with no session or flag nor one whose category is denied (never collected).
// Readers of each tracker's sessions, started with it, read to their end every session that
// differs from the last one an event had; a reader started mid-run reads the current session
// first, or only that once the tracker has finished.

import AsyncQueues
import Foundation
import FuzzSupport
import Instrumentation
import Synchronization
import Trackers
import Events

struct Viewed: Event {
    var number: Int
    var flag: Int
}

struct AdClicked: Event {
    static let consentCategory = ConsentCategory.advertising
    var number: Int
    var flag: Int
}

struct ChatOpened: Event {
    static let consentCategory = ConsentCategory.functional
    var number: Int
    var flag: Int
}

let categories: [ConsentCategory] = [.analytics, .advertising, .functional]

/// The sessions a track's context may hold, by index; 0 stands for none (its identifier unused).
let sessionIdentifiers: [UUID] = (0 ... 3).map { index in
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(index)))
}

/// The deduplicated copies' identity: an event's flag, or nil for flag 0.
@Sendable func identity(of record: EventRecord) -> Int? {
    let flag: Int
    switch record.event {
    case let event as Viewed: flag = event.flag
    case let event as AdClicked: flag = event.flag
    case let event as ChatOpened: flag = event.flag
    default: return nil
    }
    return flag == 0 ? nil : flag
}

/// What the gate should do.
struct Model {
    let limit: Int
    var statuses: [ConsentCategory: ConsentStatus] = [:]
    /// Held records: number, category and tracker.
    var held: [(number: Int, category: ConsentCategory, tracker: Int)] = []
    var delivered: [[Int]] = [[], []]
    var finished: [Bool] = [false, false]
    /// What a reader of each category, started with the consent, should read.
    var categoryReads: [[ConsentStatus]] = categories.map { _ in [.undecided] }
    /// What a reader of every category, started with the consent, should read.
    var allReads: [ConsentDecision] = []
    // Optionals by `Array(repeating:count:)`, not a literal: AddressSanitizer reports a
    // global-buffer-overflow copying the statically initialized `[nil, nil]` of `Int?`, whose
    // last element the compiler lays out by size rather than stride.
    /// Each tracker's session reached last (an index into `sessionIdentifiers`), if any.
    var sessions = [Int?](repeating: nil, count: 2)
    /// What a reader of each tracker's sessions, started with it, should read.
    var sessionReads: [[Int]] = [[], []]
    /// Each tracker's deduplicated copy's latest session, and the flags seen in it.
    var deduplicationSessions = [Int?](repeating: nil, count: 2)
    var seenFlags: [Set<Int>] = [[], []]

    /// Whether every tracker has finished, which ends every reader of the decisions.
    var readersEnded: Bool {
        finished.allSatisfy { $0 }
    }

    /// Tracks `number` on `tracker` in `session` (0 for none), through its deduplicated copy if
    /// `deduplicated`, returning the reports it makes.
    mutating func track(_ number: Int, _ category: ConsentCategory, on tracker: Int, session: Int, flag: Int, deduplicated: Bool) -> [ConsentDropReport] {
        // A finished tracker drops what it is given.
        guard !finished[tracker] else { return [] }
        if session != 0, sessions[tracker] != session {
            sessions[tracker] = session
            sessionReads[tracker].append(session)
        }
        if deduplicated, session != 0, flag != 0, statuses[category] != .denied {
            if deduplicationSessions[tracker] != session {
                deduplicationSessions[tracker] = session
                seenFlags[tracker] = []
            }
            // A duplicate is dropped unreported.
            guard seenFlags[tracker].insert(flag).inserted else { return [] }
        }
        switch statuses[category, default: .undecided] {
        case .granted:
            delivered[tracker].append(number)
        case .denied:
            break
        case .undecided:
            held.append((number, category, tracker))
            if held.count > limit {
                let dropped = Date(timeIntervalSince1970: Double(held.removeFirst().number))
                return [.heldRecordLimit(recordCount: 1, timestamps: dropped ... dropped)]
            }
        }
        return []
    }

    /// Decides `category`, returning the reports it makes: one per tracker that held any of it.
    mutating func decide(_ category: ConsentCategory, _ status: ConsentStatus) -> [ConsentDropReport] {
        if !readersEnded, statuses[category, default: .undecided] != status, let index = categories.firstIndex(of: category) {
            categoryReads[index].append(status)
            allReads.append(ConsentDecision(category: category, status: status))
        }
        statuses[category] = status
        var reports: [ConsentDropReport] = []
        for tracker in finished.indices where !finished[tracker] {
            let decided = held.filter { $0.category == category && $0.tracker == tracker }.map(\.number)
            held.removeAll { $0.category == category && $0.tracker == tracker }
            if status == .granted {
                delivered[tracker] += decided
            } else if let range = Self.range(decided) {
                reports.append(.denied(category: category, recordCount: decided.count, timestamps: range))
            }
        }
        return reports
    }

    /// Finishes `tracker`, returning the reports it makes.
    mutating func finish(_ tracker: Int) -> [ConsentDropReport] {
        let dropped = held.filter { $0.tracker == tracker }.map(\.number)
        held.removeAll { $0.tracker == tracker }
        finished[tracker] = true
        guard let range = Self.range(dropped) else { return [] }
        return [.finishedUndecided(recordCount: dropped.count, timestamps: range)]
    }

    static func range(_ numbers: [Int]) -> ClosedRange<Date>? {
        guard let low = numbers.min(), let high = numbers.max() else { return nil }
        return Date(timeIntervalSince1970: Double(low)) ... Date(timeIntervalSince1970: Double(high))
    }
}

/// A value shared with a closure: a `Mutex` itself can't be captured, as it can't be copied.
final class Shared<Value: Sendable>: Sendable {
    let value: Mutex<Value>

    init(_ value: Value) {
        self.value = Mutex(value)
    }
}

/// Runs `body` to completion from synchronous code: the fuzzer's callback can't await.
func blocking<Value: Sendable>(_ body: @escaping @Sendable () async -> Value) -> Value {
    let result = Shared<Value?>(nil)
    let done = DispatchSemaphore(value: 0)
    Task {
        let value = await body()
        result.value.withLock { $0 = value }
        done.signal()
    }
    done.wait()
    // The task set it before signalling.
    return result.value.withLock { $0! }
}

/// The numbers of `tracker`'s records, read until they end.
func numbers(of tracker: Tracker) -> [Int] {
    blocking {
        var numbers: [Int] = []
        for await record in tracker.records {
            switch record.event {
            case let event as Viewed: numbers.append(event.number)
            case let event as AdClicked: numbers.append(event.number)
            case let event as ChatOpened: numbers.append(event.number)
            default: break
            }
        }
        return numbers
    }
}

/// The next `count` reports, waiting for each.
func next(_ count: Int, of reports: AsyncQueue<ConsentDropReport>) -> [ConsentDropReport] {
    blocking {
        var iterator = reports.makeAsyncIterator()
        var next: [ConsentDropReport] = []
        while next.count < count, let report = await iterator.next() {
            next.append(report)
        }
        return next
    }
}

/// Whether `actual` holds the reports `expected` does, as many times each, in any order.
func sameReports(_ actual: [ConsentDropReport], _ expected: [ConsentDropReport]) -> Bool {
    var remaining = actual
    for report in expected {
        guard let index = remaining.firstIndex(of: report) else { return false }
        remaining.remove(at: index)
    }
    return remaining.isEmpty
}

/// Every element of `stream`, read until it ends.
func elements<Element: Sendable>(of stream: AsyncStream<Element>) -> [Element] {
    blocking {
        var elements: [Element] = []
        for await element in stream {
            elements.append(element)
        }
        return elements
    }
}

/// The first element of `stream`, waiting for it.
func first<Element: Sendable>(of stream: AsyncStream<Element>) -> Element? {
    blocking {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }
}

/// Runs `input`'s operations and checks them against the model; returns the consent's reports.
func run(_ input: inout FuzzInput, model: inout Model) -> AsyncQueue<ConsentDropReport> {
    let consent: Consent
    do {
        consent = try Consent(heldRecordLimit: model.limit)
    } catch {
        // The model's limit is in 0 ... 4, every one of which the initializer accepts.
        check(false, "Consent refused the limit \(model.limit)")
        consent = Consent()
    }
    let reports = consent.dropReports
    let clock = Shared(0)
    let trackers = (0 ..< 2).map { _ in Tracker(consent: consent, now: { Date(timeIntervalSince1970: Double(clock.value.withLock { $0 })) }) }
    let categoryReaders = categories.map { consent.statuses(of: $0) }
    let allReader = consent.decisions()
    let sessionReaders = trackers.map { $0.sessions() }
    // Each tracker, its deduplicated copy, and a copy of that copy, which shares its memory.
    let copies = trackers.map { tracker in
        let deduplicated = tracker.deduplicated(within: SessionKey.self, by: identity(of:))
        return [tracker, deduplicated, deduplicated.enriched(by: Enricher { _ in })]
    }
    var number = 0
    while !input.isEmpty {
        let operation = input.int(below: 6)
        let category = categories[input.int(below: categories.count)]
        let tracker = input.int(below: trackers.count)
        let expected: [ConsentDropReport]
        switch operation {
        case 0, 1:
            number += 1
            clock.value.withLock { $0 = number }
            let session = input.int(below: sessionIdentifiers.count)
            let copy = input.int(below: 3)
            let flag = input.int(below: 3)
            var context = ServiceContext.topLevel
            context[SessionKey.self] = session == 0 ? nil : sessionIdentifiers[session]
            let sut = copies[tracker][copy]
            ServiceContext.withValue(context) {
                switch categories.firstIndex(of: category) {
                case 0: sut.track(Viewed(number: number, flag: flag))
                case 1: sut.track(AdClicked(number: number, flag: flag))
                default: sut.track(ChatOpened(number: number, flag: flag))
                }
            }
            expected = model.track(number, category, on: tracker, session: session, flag: flag, deduplicated: copy != 0)
        case 2:
            let status: ConsentStatus = input.int(below: 2) == 0 ? .granted : .denied
            if status == .granted {
                consent.grant(category)
            } else {
                consent.deny(category)
            }
            expected = model.decide(category, status)
        case 3:
            let status = model.statuses[category, default: .undecided]
            let reader = consent.statuses(of: category)
            if model.readersEnded {
                let actual = elements(of: reader)
                check(actual == [status], "a reader started after the trackers finished read \(actual), model \([status])")
            } else {
                // Let go after its first status, which ends it.
                let actual = first(of: reader)
                check(actual == status, "a reader started mid-run read \(String(describing: actual)) first, model \(status)")
            }
            expected = []
        case 4:
            let current = model.sessions[tracker].map { [sessionIdentifiers[$0]] } ?? []
            let reader = trackers[tracker].sessions()
            if model.finished[tracker] {
                let actual = elements(of: reader)
                check(actual == current, "a session reader started after tracker \(tracker) finished read \(actual), model \(current)")
            } else if let session = current.first {
                // Let go after its first session, which ends it.
                let actual = first(of: reader)
                check(actual == session, "a session reader started mid-run read \(String(describing: actual)) first, model \(String(describing: session))")
            }
            // A reader of a tracker with no session yet would wait for one.
            expected = []
        default:
            // A finished tracker finishing again changes nothing in the model or the gate.
            guard !model.finished[tracker] else { continue }
            let finishing = trackers[tracker]
            blocking { await finishing.finish() }
            expected = model.finish(tracker)
        }
        let flushing = trackers
        blocking {
            for tracker in flushing {
                await tracker.flush()
            }
        }
        let actual = next(expected.count, of: reports)
        check(sameReports(actual, expected), "reported \(actual), model \(expected)")
        check(consent.heldRecordCount == model.held.count, "held \(consent.heldRecordCount), model holds \(model.held.count)")
    }
    for tracker in trackers.indices where !model.finished[tracker] {
        let finishing = trackers[tracker]
        blocking { await finishing.finish() }
        let expected = model.finish(tracker)
        let actual = next(expected.count, of: reports)
        check(sameReports(actual, expected), "reported \(actual) at the end, model \(expected)")
    }
    for tracker in trackers.indices {
        let actual = numbers(of: trackers[tracker])
        check(actual == model.delivered[tracker], "tracker \(tracker) delivered \(actual), model \(model.delivered[tracker])")
    }
    for (index, reader) in categoryReaders.enumerated() {
        let actual = elements(of: reader)
        check(actual == model.categoryReads[index], "the reader of \(categories[index]) read \(actual), model \(model.categoryReads[index])")
    }
    let actualDecisions = elements(of: allReader)
    check(actualDecisions == model.allReads, "the reader of every category read \(actualDecisions), model \(model.allReads)")
    for (index, reader) in sessionReaders.enumerated() {
        let actual = elements(of: reader)
        let expected = model.sessionReads[index].map { sessionIdentifiers[$0] }
        check(actual == expected, "the session reader of tracker \(index) read \(actual), model \(expected)")
    }
    return reports
}

@main
enum FuzzTrackers {
    static func main() {
        runFuzzer { input in
            var model = Model(limit: input.int(in: 0 ... 4))
            // The consent goes away as run returns, which ends its reports after the last.
            let reports = run(&input, model: &model)
            let actual = next(Int.max, of: reports)
            check(actual.isEmpty, "reported \(actual) beyond the model's")
        }
    }
}
