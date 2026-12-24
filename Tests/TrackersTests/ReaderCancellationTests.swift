import Dispatch
import Events
import Foundation
import Instrumentation
import Synchronization
import Testing
import Trackers

/// Readers of a consent's decisions and a tracker's sessions, cancelled or started while a value is
/// on its way to them.
@Suite("Readers' streams: cancelling and starting during a yield", .timeLimit(.minutes(1)))
struct ReaderCancellationTests {
    struct Tapped: Event {}

    /// Runs its tasks one at a time, and `onResume` once, on the thread that resumes one of them
    /// next, before that thread goes on.
    final class ResumptionExecutor: TaskExecutor {
        let queue = DispatchQueue(label: "ReaderCancellationTests.ResumptionExecutor")
        let onResume = Mutex<(@Sendable () -> Void)?>(nil)

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            let action = onResume.withLock { onResume in
                defer { onResume = nil }
                return onResume
            }
            action?()
            queue.async {
                job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
        }
    }

    @Test("Cancelling readers of the decisions while another thread grants and denies never hangs")
    func cancelledDuringDecisions() async {
        let sut = Consent()
        let tracker = Tracker(consent: sut)
        let isDone = Mutex(false)
        let (decided, decidedContinuation) = AsyncStream.makeStream(of: Void.self)
        DispatchQueue.global().async {
            while !isDone.withLock({ $0 }) {
                sut.grant(.analytics)
                sut.deny(.analytics)
            }
            decidedContinuation.finish()
        }

        for _ in 0..<2000 {
            await withTaskGroup(of: Void.self) { group in
                let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
                group.addTask {
                    for await _ in sut.statuses(of: .analytics) { startedContinuation.yield() }
                }
                group.addTask {
                    for await _ in sut.decisions() { startedContinuation.yield() }
                }
                var iterator = started.makeAsyncIterator()
                await iterator.next()
                group.cancelAll()
            }
        }
        isDone.withLock { $0 = true }
        for await _ in decided {}

        #expect(sut.status(of: .analytics) == .denied)
        await tracker.finish()
    }

    @Test("Cancelling readers of the sessions while new ones start never hangs")
    func cancelledDuringSessions() async {
        let sut = Tracker()
        let isDone = Mutex(false)
        let (tracked, trackedContinuation) = AsyncStream.makeStream(of: Void.self)
        DispatchQueue.global().async {
            while !isDone.withLock({ $0 }) {
                var context = ServiceContext.topLevel
                context[SessionKey.self] = UUID()
                ServiceContext.withValue(context) {
                    sut.track(Tapped())
                }
                // The worker keeps up, so sessions go on starting until the last reader is gone.
                usleep(20)
            }
            trackedContinuation.finish()
        }

        for _ in 0..<2000 {
            await withTaskGroup(of: Void.self) { group in
                let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
                for _ in 0..<2 {
                    group.addTask {
                        for await _ in sut.sessions() { startedContinuation.yield() }
                    }
                }
                var iterator = started.makeAsyncIterator()
                await iterator.next()
                group.cancelAll()
            }
        }
        isDone.withLock { $0 = true }
        for await _ in tracked {}
        await sut.finish()

        #expect(sut.sessionStreamCount == 0)
    }

    @Test("A decision made while another is being yielded reaches every reader after it")
    func decisionDuringYield() async {
        let sut = Consent()
        let tracker = Tracker(consent: sut)
        let executor = ResumptionExecutor()
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let expected: [ConsentStatus] = [.undecided, .granted, .denied]
        let readers = (0..<2).map { _ in
            let stream = sut.statuses(of: .analytics)
            return Task(executorPreference: executor) {
                var read: [ConsentStatus] = []
                for await status in stream {
                    read.append(status)
                    startedContinuation.yield()
                }
                return read
            }
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        await iterator.next()
        // Both readers now wait for a change: the queue has run each until it suspended.
        executor.queue.sync {}

        executor.onResume.withLock { $0 = { sut.deny(.analytics) } }
        sut.grant(.analytics)
        await tracker.finish()

        for reader in readers {
            let actual = await reader.value
            #expect(actual == expected)
        }
    }

    @Test("The last tracker finishing while a decision is being yielded ends the streams after it")
    func finishDuringYield() async {
        let sut = Consent()
        let tracker = Tracker(consent: sut)
        let executor = ResumptionExecutor()
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let expected: [ConsentStatus] = [.undecided, .granted]
        let readers = (0..<2).map { _ in
            let stream = sut.statuses(of: .analytics)
            return Task(executorPreference: executor) {
                var read: [ConsentStatus] = []
                for await status in stream {
                    read.append(status)
                    startedContinuation.yield()
                }
                return read
            }
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        await iterator.next()
        // Both readers now wait for a change: the queue has run each until it suspended.
        executor.queue.sync {}

        executor.onResume.withLock { onResume in
            onResume = {
                let finished = DispatchSemaphore(value: 0)
                Task {
                    await tracker.finish()
                    finished.signal()
                }
                finished.wait()
            }
        }
        // On a thread of its own, as it blocks until the tracker has finished.
        DispatchQueue.global().async { sut.grant(.analytics) }

        for reader in readers {
            let actual = await reader.value
            #expect(actual == expected)
        }
    }

    @Test("A reader resumed by a new session finds the tracker's sessions unlocked")
    func sessionsUnlockedDuringYield() async {
        let session = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
        let sut = Tracker()
        let executor = ResumptionExecutor()
        let stream = sut.sessions()
        let counted = Mutex<Int?>(nil)
        let expected = [session]
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let reader = Task(executorPreference: executor) {
            startedContinuation.yield()
            var read: [UUID] = []
            for await session in stream {
                read.append(session)
            }
            return read
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        // The reader now waits for a session: the queue has run it until it suspended.
        executor.queue.sync {}

        executor.onResume.withLock { onResume in
            onResume = {
                let count = sut.sessionStreamCount
                counted.withLock { $0 = count }
            }
        }
        var context = ServiceContext.topLevel
        context[SessionKey.self] = session
        ServiceContext.withValue(context) {
            sut.track(Tapped())
        }
        await sut.finish()

        let actual = await reader.value
        #expect(actual == expected)
        #expect(counted.withLock { $0 } == 1)
    }

    @Test("Decisions made from several threads at once reach every reader in one order, ending with the status now")
    func concurrentDecisionsInOneOrder() async {
        for _ in 0..<50 {
            let sut = Consent()
            let tracker = Tracker(consent: sut)
            let everyCategory = [sut.decisions(), sut.decisions()]
            let analytics = [sut.statuses(of: .analytics), sut.statuses(of: .analytics)]

            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        for _ in 0..<25 {
                            sut.grant(.analytics)
                            sut.grant(.advertising)
                            sut.deny(.analytics)
                            sut.deny(.advertising)
                        }
                    }
                }
            }
            await tracker.finish()

            var decisions: [[ConsentDecision]] = []
            for stream in everyCategory {
                var read: [ConsentDecision] = []
                for await decision in stream { read.append(decision) }
                decisions.append(read)
            }
            #expect(decisions[0] == decisions[1])
            #expect(decisions[0].last { $0.category == .advertising }?.status == sut.status(of: .advertising))
            let expected = [.undecided] + decisions[0].filter { $0.category == .analytics }.map(\.status)
            for stream in analytics {
                var actual: [ConsentStatus] = []
                for await status in stream { actual.append(status) }
                #expect(actual == expected)
                #expect(actual.last == sut.status(of: .analytics))
            }
        }
    }

    @Test("A reader started while a decision is made gets it once: as its first status or as a change")
    func startedDuringDecision() async {
        let afterTheDecision: [ConsentStatus] = [.granted]
        let beforeTheDecision: [ConsentStatus] = [.undecided, .granted]
        for _ in 0..<1000 {
            let sut = Consent()
            let tracker = Tracker(consent: sut)

            async let decision: Void = sut.grant(.analytics)
            async let started = sut.statuses(of: .analytics)
            let stream = await started
            await decision
            await tracker.finish()

            var actual: [ConsentStatus] = []
            for await status in stream { actual.append(status) }
            #expect(actual == afterTheDecision || actual == beforeTheDecision)
        }
    }
}
