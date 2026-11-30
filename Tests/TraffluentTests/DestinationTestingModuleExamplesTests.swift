// The example of the DestinationTesting module's landing article
// (Sources/DestinationTesting/DestinationTesting.docc/DestinationTesting.md), verbatim, so the
// article cannot drift from the code. Google Analytics's factory is compiled for macOS and Linux
// alone.

#if os(macOS) || os(Linux)
import DestinationTesting
import GoogleAnalyticsEncoding
import HTTPDestinations
import Testing

@Suite("DestinationTesting module examples", .timeLimit(.minutes(1)))
struct DestinationTestingModuleExamplesTests {
    @Test(arguments: ConformanceCheck.allCases)
    func googleAnalyticsConformance(check: ConformanceCheck) async throws {
        let conformance = DestinationConformance(limit: GoogleAnalyticsBatchEncoder.batchLimit) { setup in
            try HTTPDestination.googleAnalytics(
                measurementID: "G-TEST000000", apiSecret: "testapisecret", region: .global,
                plan: setup.plan, transport: setup.transport, backoff: setup.backoff, now: { setup.timestamp })
        }
        try await conformance.expect(check)
    }
}
#endif
