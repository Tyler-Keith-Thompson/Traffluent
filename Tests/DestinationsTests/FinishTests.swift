import Afluent
import Destinations
import Events
import Foundation
import Synchronization
import Testing
import Trackers

@Suite("Destination.finish()", .timeLimit(.minutes(1)))
struct FinishTests {
    struct Tapped: Event {
        var number: Int
    }

    /// What a destination was told, in order.
    enum Call: Equatable {
        /// A batch's receive returned, with the batch's numbers.
        case received([Int])
        case finished
    }

    /// Records each batch as its receive returns, and each finish.
    final class Recorder: Destination {
        let calls = Mutex<[Call]>([])

        func receive(_ batch: [EventRecord]) async {
            calls.withLock { $0.append(.received(batch.compactMap { ($0.event as? Tapped)?.number })) }
        }

        func finish() async {
            calls.withLock { $0.append(.finished) }
        }
    }

    /// Holds its first batch until `gate` opens, after announcing it on `entered`, and records
    /// each batch as its receive returns, and each finish.
    final class Stuck: Destination {
        let entered = SingleValueSubject<Void>()
        let gate = SingleValueSubject<Void>()
        let calls = Mutex<[Call]>([])

        func receive(_ batch: [EventRecord]) async {
            if (try? entered.send()) != nil {
                try? await gate.execute()
            }
            calls.withLock { $0.append(.received(batch.compactMap { ($0.event as? Tapped)?.number })) }
        }

        func finish() async {
            calls.withLock { $0.append(.finished) }
        }
    }

    /// Yields `batches`, sends `waiting`, then waits until it is cancelled and ends, as a
    /// delivery's sequence does when the delivery is cancelled.
    struct EndsOnCancel: AsyncSequence, Sendable {
        let batches: [[EventRecord]]
        let waiting: SingleValueSubject<Void>

        func makeAsyncIterator() -> Iterator {
            Iterator(sequence: self)
        }

        struct Iterator: AsyncIteratorProtocol {
            let sequence: EndsOnCancel
            var index = 0

            mutating func next() async -> [EventRecord]? {
                if index < sequence.batches.count {
                    index += 1
                    return sequence.batches[index - 1]
                }
                let cancelled = SingleValueSubject<Void>()
                try? sequence.waiting.send()
                await withTaskCancellationHandler {
                    try? await cancelled.execute()
                } onCancel: {
                    try? cancelled.send()
                }
                return nil
            }
        }
    }

    @Test("A destination is finished once, after its last batch, when the tracker finishes")
    func finishedAfterLastBatch() async throws {
        let sut = Recorder()
        let tracker = Tracker()
        let delivery = tracker.records.batch(strategy: .count(2)).deliver(to: sut)
        let expected: [Call] = [.received([1, 2]), .received([3]), .finished]

        for number in 1 ... 3 {
            tracker.track(Tapped(number: number))
        }
        await tracker.finish()
        try await delivery.execute()

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Records still pending when a running delivery's tracker finishes are received before the destination is finished")
    func pendingRecordsBeforeFinish() async throws {
        let sut = Recorder()
        let tracker = Tracker()
        let delivery = tracker.records.batch(strategy: .count(5)).deliver(to: sut)
        let expected: [Call] = [.received([1, 2]), .finished]
        let running = Task { try await delivery.execute() }

        tracker.track(Tapped(number: 1))
        tracker.track(Tapped(number: 2))
        await tracker.finish()
        try await running.value

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Each of several destinations is finished once, after its own last batch")
    func severalDestinations() async throws {
        let first = Recorder()
        let second = Recorder()
        let third = Recorder()
        let tracker = Tracker()
        let delivery = tracker.records.batch(strategy: .count(1)).deliver(to: first, second, third)
        let expected: [Call] = [.received([1]), .received([2]), .finished]

        tracker.track(Tapped(number: 1))
        tracker.track(Tapped(number: 2))
        await tracker.finish()
        try await delivery.execute()

        #expect(first.calls.withLock { $0 } == expected)
        #expect(second.calls.withLock { $0 } == expected)
        #expect(third.calls.withLock { $0 } == expected)
    }

    @Test("A tracker that finishes with no records still finishes each destination once")
    func noRecords() async throws {
        let first = Recorder()
        let second = Recorder()
        let tracker = Tracker()
        let delivery = tracker.records.batch().deliver(to: first, second)
        let expected: [Call] = [.finished]

        await tracker.finish()
        try await delivery.execute()

        #expect(first.calls.withLock { $0 } == expected)
        #expect(second.calls.withLock { $0 } == expected)
    }

    @Test("A destination still receiving when the sequence ends is finished only once that receive returns")
    func finishWaitsForReceive() async throws {
        let sut = Stuck()
        let (batches, input) = AsyncStream.makeStream(of: [EventRecord].self)
        let delivery = batches.deliver(to: sut)
        let expected: [Call] = [.received([1]), .finished]
        let running = Task { try await delivery.execute() }
        input.yield([EventRecord(event: Tapped(number: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)])
        try await sut.entered.execute()
        input.finish()

        try sut.gate.send()
        try await running.value

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A destination slower than another is finished after its own last batch, not when the other is")
    func slowDestinationFinishedLast() async throws {
        /// Announces its finish on `finished`.
        final class Announcer: Destination {
            let finished = SingleValueSubject<Void>()

            func receive(_ batch: [EventRecord]) async {}

            func finish() async {
                try? finished.send()
            }
        }
        let slow = Stuck()
        let fast = Announcer()
        let (batches, input) = AsyncStream.makeStream(of: [EventRecord].self)
        let delivery = batches.deliver(to: slow, fast)
        let expected: [Call] = [.received([1]), .received([2]), .finished]
        let running = Task { try await delivery.execute() }
        func record(_ number: Int) -> EventRecord {
            EventRecord(event: Tapped(number: number), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)
        }
        input.yield([record(1)])
        try await slow.entered.execute()
        input.yield([record(2)])
        input.finish()
        // The other destination is finished once the sequence has ended, while this one still
        // has its second batch waiting.
        try await fast.finished.execute()

        try slow.gate.send()
        try await running.value

        let actual = slow.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A cancelled delivery that had read nothing finishes no destination")
    func cancelledBeforeAnyBatch() async throws {
        let sut = Recorder()
        let waiting = SingleValueSubject<Void>()
        let delivery = EndsOnCancel(batches: [], waiting: waiting).deliver(to: sut)
        let expected: [Call] = []
        let running = Task { try await delivery.execute() }
        try await waiting.execute()

        running.cancel()
        _ = await running.result

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A cancelled delivery doesn't finish a destination it delivered batches to")
    func cancelledAfterBatches() async throws {
        let sut = Recorder()
        let waiting = SingleValueSubject<Void>()
        let batch = [EventRecord(event: Tapped(number: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)]
        let delivery = EndsOnCancel(batches: [batch], waiting: waiting).deliver(to: sut)
        let running = Task { try await delivery.execute() }
        try await waiting.execute()

        running.cancel()
        _ = await running.result

        let actual = sut.calls.withLock { $0 }
        #expect(!actual.contains(.finished))
    }

    @Test("A cancelled delivery doesn't finish a destination, and a new delivery to it finishes it once, after its batches")
    func newDeliveryAfterCancel() async throws {
        let sut = Recorder()
        let waiting = SingleValueSubject<Void>()
        let cancelled = EndsOnCancel(batches: [], waiting: waiting).deliver(to: sut)
        let tracker = Tracker()
        let expected: [Call] = [.received([1]), .finished]
        let running = Task { try await cancelled.execute() }
        try await waiting.execute()
        running.cancel()
        _ = await running.result
        tracker.track(Tapped(number: 1))
        await tracker.finish()

        try await tracker.records.batch(strategy: .count(5)).deliver(to: sut).execute()

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A delivery whose sequence throws finishes no destination")
    func failedSequence() async throws {
        struct Broken: Error {}
        let sut = Recorder()
        let (batches, input) = AsyncThrowingStream.makeStream(of: [EventRecord].self)
        let delivery = batches.deliver(to: sut)
        let expected: [Call] = [.received([1])]
        input.yield([EventRecord(event: Tapped(number: 1), timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil)])
        input.finish(throwing: Broken())

        await #expect(throws: Broken.self) {
            try await delivery.execute()
        }

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Executing a finished delivery again finishes each destination again")
    func executeAgain() async throws {
        let sut = Recorder()
        let tracker = Tracker()
        let delivery = tracker.records.batch(strategy: .count(5)).deliver(to: sut)
        let expected: [Call] = [.received([1]), .finished, .finished]
        tracker.track(Tapped(number: 1))
        await tracker.finish()
        try await delivery.execute()

        try await delivery.execute()

        let actual = sut.calls.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A destination that doesn't implement finish() is delivered to as before")
    func defaultFinish() async throws {
        let sut = InMemoryDestination()
        let tracker = Tracker()
        let delivery = tracker.records.batch(strategy: .count(5)).deliver(to: sut)
        let expected = [1]

        tracker.track(Tapped(number: 1))
        await tracker.finish()
        try await delivery.execute()

        #expect(sut.events(of: Tapped.self).map(\.number) == expected)
    }
}
