import Afluent
import Destinations
import Events
import Foundation
import Persistence
import Synchronization
import Testing
import Trackers

@Suite("RecordStore: consent withdrawal", .timeLimit(.minutes(1)))
struct RecordStoreConsentWithdrawalTests {
    struct Tapped: Event, Equatable {
        var number: Int
    }

    /// An event of a category other than Tapped's.
    struct Opened: Event, Equatable {
        static let consentCategory = ConsentCategory.functional
        var number: Int
    }

    /// Holds every batch until `gate` opens, after announcing the first on `entered`.
    final class Stuck: Destination {
        let entered = SingleValueSubject<Void>()
        let gate = SingleValueSubject<Void>()
        let received = Mutex<[EventRecord]>([])

        func receive(_ batch: [EventRecord]) async {
            try? entered.send()
            try? await gate.execute()
            received.withLock { $0 += batch }
        }
    }

    @Test("Stored records a denial stops are forgotten by the store, so reopening it recovers none of them", arguments: StoreKind.all)
    func forgotten(kind: StoreKind) async throws {
        let path = StoreKind.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try kind.open(at: path, events: [Tapped.self, Opened.self]).store
        let consent = Consent([.analytics: .granted, .functional: .granted])
        let tracker = Tracker(store: store, consent: consent)
        let recorder = InMemoryDestination()
        tracker.track(Tapped(number: 1))
        tracker.track(Opened(number: 2))
        tracker.track(Tapped(number: 3))
        await tracker.flush()
        let actualWritten = store.pendingRecordCount

        consent.deny(.analytics)
        await tracker.finish()
        try await tracker.records.batch(strategy: .count(2)).deliver(to: recorder).execute()

        #expect(actualWritten == 3)
        #expect(recorder.records.count == 1)
        #expect(recorder.events(of: Opened.self) == [Opened(number: 2)])
        #expect(store.pendingRecordCount == 0)
        let copy = path + "-copy"
        defer { try? FileManager.default.removeItem(atPath: copy) }
        try FileManager.default.copyItem(atPath: path, toPath: copy)
        #expect(try kind.open(at: copy, events: [Tapped.self, Opened.self]).store.takeRecoveredRecords().isEmpty)
    }

    @Test("A batch a full buffer dropped is read back without the records denied meanwhile, which the store forgets and the consent reports once", arguments: StoreKind.all)
    func readBack(kind: StoreKind) async throws {
        let path = StoreKind.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let timestamp = Date(timeIntervalSince1970: 5)
        let store = try kind.open(at: path, events: [Tapped.self, Opened.self]).store
        let consent = Consent([.analytics: .granted, .functional: .granted])
        let tracker = Tracker(store: store, consent: consent, now: { timestamp })
        let destination = Stuck()
        let sut = try tracker.records.batch(strategy: .count(2)).deliver(to: destination, batchBufferLimit: 1)
        let running = Task { try await sut.execute() }
        var drops = sut.bufferDropReports.makeAsyncIterator()
        let expectedReport = ConsentDropReport.denied(category: .analytics, recordCount: 1, timestamps: timestamp ... timestamp)
        tracker.track(Opened(number: 1))
        tracker.track(Opened(number: 2))
        try await destination.entered.execute()
        // 3 and 4 wait in the buffer until 5 and 6 replace them.
        tracker.track(Tapped(number: 3))
        tracker.track(Opened(number: 4))
        tracker.track(Opened(number: 5))
        tracker.track(Opened(number: 6))
        _ = await drops.next()

        consent.deny(.analytics)
        try destination.gate.send()
        await tracker.finish()
        try await running.value

        var reports = consent.dropReports.makeAsyncIterator()
        let actual = destination.received.withLock { $0 }
        #expect(await reports.next() == expectedReport)
        #expect(actual.count == 5)
        #expect(actual.compactMap { ($0.event as? Opened)?.number } == [1, 2, 5, 6, 4])
        #expect(store.pendingRecordCount == 0)
    }
}

extension RecordStoreConsentWithdrawalTests.Tapped: Codable {}

extension RecordStoreConsentWithdrawalTests.Opened: Codable {}
