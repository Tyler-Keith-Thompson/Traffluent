// The "Migrating from analytics-swift" article's (Sources/Traffluent/Traffluent.docc/
// MigratingFromAnalyticsSwift.md) example of `Tracker.bootstrap`, verbatim. An exit test, in a
// file of its own: its body runs in a child process, which iOS, tvOS, watchOS and visionOS cannot
// start. A child process because the bootstrapped tracker is the process's default for good, and
// nothing can reset it, so bootstrapping in the test process would change `Tracker.current` for
// every other test running beside it.

import Foundation
import Testing
import Traffluent

// Private: its events share their names with other events of this test target, and @Event
// leaves a private type's events out of the link check of names (DefiningEvents, Limits).
@Suite("Migrating from analytics-swift examples: bootstrap", .timeLimit(.minutes(1)))
private struct MigratingFromAnalyticsSwiftExamplesExitTests {
    @Event(name: "Product Added")
    struct ProductAdded {
        var sku: String
        var quantity: Int
    }

    @Test("The bootstrapped tracker takes the place of a shared instance where nothing is bound")
    func bootstrappedTrackerInPlaceOfSharedInstance() async {
        await #expect(processExitsWith: .success) {
            let tracker = Tracker(enrichers: [.sessions()])
            try Tracker.bootstrap(tracker)  // once, in your App's init()
            let upload = Task.detached {
                Tracker.current.track(ProductAdded(sku: "canvas-tote", quantity: 1))
            }
            await upload.value
            await tracker.finish()
            let expected = ["canvas-tote"]

            var actual: [String] = []
            for await record in tracker.records {
                if let event = record.event as? ProductAdded {
                    actual.append(event.sku)
                }
            }
            guard actual == expected else { exit(EXIT_FAILURE) }
        }
    }
}
