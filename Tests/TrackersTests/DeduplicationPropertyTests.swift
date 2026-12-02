// Property tests: a deduplicated copy keeps exactly what a naive model keeps, and a tracker's
// session readers see exactly the sessions a naive model sees, over any run of events.

import Events
import Foundation
import Instrumentation
import PropertyBased
import Testing
import Trackers
import TraffluentTestSupport

@Suite("Deduplication and sessions: properties", .timeLimit(.minutes(1)))
struct DeduplicationPropertyTests {
    struct Exposed: Event {
        var flag: Int
        var number: Int
    }

    enum GroupKey: ServiceContextKey {
        typealias Value = Int
    }

    @Test("Any run of events keeps what a model remembering every identity of each run of one value keeps", .tags(.randomized))
    func matchesModel() async {
        // Each operation is a group (0 for none, else 1-3) and a flag (0 for no identity, else 1-3).
        await propertyCheck(count: 200, input: Gen.int(in: 0 ... 3).array(of: 0 ... 40), Gen.int(in: 0 ... 3).array(of: 40)) { groups, flags in
            // The model: the identities seen since the group last changed, as a list scanned in
            // full, the group taken from records that have one and an identity.
            var expected: [Int] = []
            var latestGroup: Int?
            var seen: [Int] = []
            for (number, group) in groups.enumerated() {
                guard group != 0, flags[number] != 0 else {
                    expected.append(number)
                    continue
                }
                if latestGroup != group {
                    latestGroup = group
                    seen = []
                }
                if !seen.contains(flags[number]) {
                    seen.append(flags[number])
                    expected.append(number)
                }
            }

            let tracker = Tracker()
            let sut = tracker.deduplicated(within: GroupKey.self) { record -> Int? in
                guard let exposed = record.event as? Exposed, exposed.flag != 0 else { return nil }
                return exposed.flag
            }
            for (number, group) in groups.enumerated() {
                var context = ServiceContext.topLevel
                context[GroupKey.self] = group == 0 ? nil : group
                ServiceContext.withValue(context) {
                    sut.track(Exposed(flag: flags[number], number: number))
                }
            }
            await tracker.finish()

            var actual: [Int] = []
            for await record in tracker.records {
                actual.append((record.event as? Exposed)?.number ?? -1)
            }
            #expect(actual == expected, "groups \(groups), flags \(flags)")
        }
    }

    @Test("Any run of events yields to a session reader each session that differs from the last one a record had", .tags(.randomized))
    func sessionsMatchModel() async {
        // Each operation is a session (0 for none, else 1-3).
        await propertyCheck(count: 200, input: Gen.int(in: 0 ... 3).array(of: 0 ... 40)) { sessions in
            let identifiers = (0 ... 3).map { index in
                UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(index)))
            }
            var expected: [UUID] = []
            for session in sessions where session != 0 && expected.last != identifiers[session] {
                expected.append(identifiers[session])
            }

            let sut = Tracker()
            let stream = sut.sessions()
            for (number, session) in sessions.enumerated() {
                var context = ServiceContext.topLevel
                context[SessionKey.self] = session == 0 ? nil : identifiers[session]
                ServiceContext.withValue(context) {
                    sut.track(Exposed(flag: 0, number: number))
                }
            }
            await sut.finish()

            var actual: [UUID] = []
            for await session in stream {
                actual.append(session)
            }
            #expect(actual == expected, "sessions \(sessions)")
        }
    }
}
