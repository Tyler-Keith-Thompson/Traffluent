// Property test against a naive reference: whatever the batch size and the number of events, each
// of three destinations is told of the events' chunks of the size, in order, then finished once.

import Destinations
import Events
import PropertyBased
import Synchronization
import TraffluentTestSupport
import Testing
import Trackers

@Suite("Destination.finish(): properties", .timeLimit(.minutes(1)))
struct FinishPropertyTests {
    struct Tapped: Event {
        var number: Int
    }

    /// What a destination was told, in order.
    enum Call: Equatable {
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

    @Test("Each of several destinations receives the events in chunks of the count, then is finished once", .tags(.randomized))
    func batchesThenFinish() async {
        await propertyCheck(count: 200, input: Gen.int(in: 1 ... 6), Gen.int(in: 0 ... 30)) { size, total in
            let destinations = [Recorder(), Recorder(), Recorder()]
            let tracker = Tracker()
            let sut = tracker.records.batch(strategy: .count(size)).deliver(to: destinations[0], destinations[1], destinations[2])
            let numbers = Array(0 ..< total)
            let expected = stride(from: 0, to: total, by: size).map { Call.received(Array(numbers[$0 ..< min($0 + size, total)])) } + [.finished]

            for number in numbers {
                tracker.track(Tapped(number: number))
            }
            await tracker.finish()
            try await sut.execute()

            for destination in destinations {
                #expect(destination.calls.withLock { $0 } == expected)
            }
        }
    }
}
