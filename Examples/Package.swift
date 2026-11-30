// swift-tools-version: 6.4
import PackageDescription

// The example store app, its server, its command-line run, a destination over a vendor's SDK and
// the HTTP encodings of vendors' APIs, in their own package so the published library never depends
// on what they use (Hummingbird, ViewInspector, PostHog's SDK, swift-crypto). Run them with the `just example-*` recipes and test them with
// `just examples-test`; see Examples/README.md.

// Hand-written Bazel files sit beside the sources the Apple apps build (Examples/Apps/ExampleApp).
let bazelFiles = ["BUILD.bazel"]

func library(_ name: String) -> Target.Dependency {
    .product(name: name, package: "Traffluent")
}

let hummingbird: Target.Dependency = .product(name: "Hummingbird", package: "hummingbird")
let logging: Target.Dependency = .product(name: "Logging", package: "swift-log")
let system: Target.Dependency = .product(name: "SystemPackage", package: "swift-system")
let httpTypes: Target.Dependency = .product(name: "HTTPTypes", package: "swift-http-types")

func tracing(_ name: String) -> Target.Dependency {
    .product(name: name, package: "swift-distributed-tracing")
}

// posthog-ios builds only on Apple platforms (it is Objective-C compatible and imports UIKit or
// AppKit), so the PostHog example links it there alone and compiles to an empty module on Linux.
let postHog: Target.Dependency = .product(
    name: "PostHog", package: "posthog-ios",
    condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS])
)
let mockable: Target.Dependency = .product(name: "Mockable", package: "Mockable")
let instrumentation = tracing("Instrumentation")

// The HTTP encodings of vendors' APIs: each an `HTTPDestination` factory and the `BatchEncoder` it
// sends with, written as WritingAVendorDestination describes, to copy into an app, and a README of
// what the vendor receives. Each takes the same products of the library, and each one's tests the
// same ones, plus what the encoding adds. Some tests import Events with @testable, for the setter
// of EventRecord.revealsSensitiveValues: a record that reveals its Sensitive values, as a
// tracker's do, made with a fixed identifier; SwiftPM builds dependencies testable in debug.
let encodingDependencies: [Target.Dependency] = [
    library("Events"), library("HTTPDestinations"), library("JSONValues"), library("PropertyJSON"),
    library("TrackingPlans"), instrumentation, logging,
]
let encodingTestDependencies: [Target.Dependency] = [
    "EncodingTestSupport",
    library("Destinations"), library("DestinationTesting"), library("EventMacros"), library("Events"),
    library("HTTPDestinations"), library("JSONValues"), library("Persistence"), library("PropertyJSON"),
    library("Sessions"), library("StandardContext"), library("Trackers"), library("TrackingPlans"),
    .product(name: "Afluent", package: "afluent"), .product(name: "Clocks", package: "swift-clocks"),
    .product(name: "PropertyBased", package: "swift-property-based"), httpTypes, instrumentation,
]

func encoding(_ name: String, _ dependencies: [Target.Dependency] = [], tests: [Target.Dependency] = []) -> [Target] {
    [
        .target(name: name, dependencies: encodingDependencies + dependencies, exclude: ["README.md"]),
        .testTarget(
            name: "\(name)Tests", dependencies: [.target(name: name)] + encodingTestDependencies + tests,
            resources: [.copy("Fixtures")]),
    ]
}

let crypto: Target.Dependency = .product(name: "Crypto", package: "swift-crypto")
let jsonSchema: Target.Dependency = .product(name: "JSONSchema", package: "swift-json-schema")
let standardContext = library("StandardContext")

let targets: [Target] = [
    // The store app, in the order it builds up: its events, the model that tracks them, the
    // analytics that deliver them, and the SwiftUI views.
    .target(name: "StoreEvents", dependencies: [library("EventMacros")], exclude: bazelFiles),
    .target(name: "StoreModel", dependencies: ["StoreEvents", library("Events"), library("Trackers")], exclude: bazelFiles),
    .target(name: "StoreAnalytics", dependencies: [
        "StoreEvents",
        library("AsyncQueues"), library("AutomaticControlTracking"), library("CollectorEncoding"), library("Destinations"),
        library("Events"), library("HTTPDestinations"), library("LifecycleTracking"), library("Persistence"),
        library("Sessions"), library("StandardContext"), library("SwiftUITracking"), library("Trackers"),
        library("TrackingPlans"),
        logging, system,
    ], exclude: bazelFiles),
    .target(name: "StoreViews", dependencies: [
        "StoreAnalytics", "StoreModel",
        library("AutomaticControlTracking"), library("AutomaticScreenTracking"), library("Events"), library("SwiftUITracking"),
        library("Trackers"), library("UIKitTracking"),
    ], exclude: bazelFiles),
    // The executable the export-tracking-plan plugin runs to write the store's tracking plan into
    // TrackingPlan/, and check-tracking-plan runs to check it; its test checks it too.
    .executableTarget(name: "StoreTrackingPlan", dependencies: ["StoreAnalytics", library("TrackingPlans")]),
    // The store's analytics on Linux, without a screen.
    .executableTarget(name: "CommandLineExample", dependencies: [
        "StoreAnalytics", "StoreModel",
        library("Events"), library("HTTPDestinations"), library("LifecycleTracking"), library("Sessions"), library("StandardContext"), library("Trackers"),
        httpTypes, system,
    ]),
    // The server: a stand-in collector for the store app, and routes that track their own requests.
    .target(name: "ExampleServer", dependencies: [library("Events"), library("Trackers"), hummingbird, httpTypes, tracing("Instrumentation"), tracing("Tracing")]),
    .executableTarget(name: "ServerExample", dependencies: ["ExampleServer", library("Destinations"), library("Trackers"), hummingbird, tracing("Tracing")]),
    // A destination that hands each record to a vendor's own SDK, PostHog's: the vendor SDK
    // appears in this package alone, never in the library's.
    .target(name: "PostHogSDKDestination", dependencies: [
        library("Destinations"), library("Events"), library("JSONValues"), library("PropertyJSON"), library("Trackers"), library("TrackingPlans"),
        logging, mockable, postHog,
    ], swiftSettings: [.define("MOCKING", .when(configuration: .debug))]),

    .testTarget(name: "StoreModelTests", dependencies: ["StoreModel", "StoreEvents", library("Events"), library("Trackers"), library("TrackerTesting")]),
    .testTarget(name: "StoreAnalyticsTests", dependencies: [
        "StoreAnalytics", "StoreEvents", "StoreModel",
        library("CollectorEncoding"), library("Events"), library("HTTPDestinations"), library("Persistence"), library("Trackers"),
        library("AsyncQueues"), library("TrackingPlans"), httpTypes, system,
        .product(name: "Afluent", package: "afluent"),
    ]),
    .testTarget(name: "StoreViewsTests", dependencies: [
        "StoreViews", "StoreAnalytics", "StoreModel", "StoreEvents",
        library("AutomaticControlTracking"), library("Events"), library("SwiftUITracking"), library("Trackers"), library("TrackerTesting"),
        .product(name: "ViewInspector", package: "viewinspector", condition: .when(platforms: [.macOS])),
    ]),
    // The vendor encodings' tests' tags.
    .target(name: "EncodingTestSupport", path: "Tests/EncodingTestSupport"),
    .testTarget(name: "PostHogSDKDestinationTests", dependencies: [
        "PostHogSDKDestination",
        library("Destinations"), library("EventMacros"), library("Events"), library("Trackers"), library("TrackingPlans"),
        mockable, tracing("Instrumentation"),
    ]),
    .testTarget(name: "StoreTrackingPlanTests", dependencies: ["StoreTrackingPlan", library("TrackingPlanTesting")]),
    .testTarget(name: "ExampleServerTests", dependencies: [
        "ExampleServer", "StoreAnalytics", "StoreEvents", "StoreModel",
        library("CollectorEncoding"), library("Destinations"), library("Events"), library("HTTPDestinations"), library("Trackers"),
        library("TrackingPlans"),
        hummingbird, .product(name: "HummingbirdTesting", package: "hummingbird"), system,
        tracing("Instrumentation"), tracing("Tracing"), tracing("InMemoryTracing"),
    ]),
]
    + encoding("PostHogEncoding", [standardContext])
    + encoding("AmplitudeEncoding", [standardContext])
    + encoding("MixpanelEncoding", [standardContext])
    + encoding("SegmentSpecEncoding", [standardContext, httpTypes], tests: [library("SwiftUITracking")])
    + encoding("SnowplowEncoding", [standardContext, httpTypes], tests: [jsonSchema])
    + encoding("TelemetryDeckEncoding", [standardContext, crypto], tests: [crypto])
    + encoding("MatomoEncoding", [standardContext])
    + encoding("HeapEncoding")
    + encoding("AptabaseEncoding", [standardContext, httpTypes])

let package = Package(
    name: "TraffluentExamples",
    platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11), .visionOS(.v2)],
    dependencies: [
        // Named, so the identity does not depend on the checkout directory's name.
        .package(name: "Traffluent", path: ".."),
        // The analytics tests' gates (SingleValueSubject); the library pins the same version.
        .package(url: "https://github.com/Tyler-Keith-Thompson/Afluent", from: "1.1.49"),
        .package(url: "https://github.com/hummingbird-project/hummingbird", from: "2.29.0"),
        // The vendor encodings' tests: a TestClock for their retries, and property tests.
        .package(url: "https://github.com/pointfreeco/swift-clocks", from: "1.1.0"),
        .package(url: "https://github.com/x-sheep/swift-property-based", from: "2.0.1"),
        // TelemetryDeck's clientUser, a SHA256 as its SDKs hash it on the device: CryptoKit on
        // Apple platforms, which Crypto re-exports there, and BoringSSL on Linux. Every major from
        // 1 has SHA256.hash(data:), so the range lets an app whose other packages cap swift-crypto
        // resolve beside it.
        .package(url: "https://github.com/apple/swift-crypto", "1.0.0"..<"6.0.0"),
        // The Snowplow encoding's tests validate what it sends against the Iglu schemas the
        // library exports. 0.x: its minor releases may break its API.
        .package(url: "https://github.com/ajevans99/swift-json-schema", .upToNextMinor(from: "0.15.0")),
        // The PostHog example's seam over the SDK, and its test double. 0.x: its minor releases
        // may break its API.
        .package(url: "https://github.com/Kolos65/Mockable", .upToNextMinor(from: "0.6.5")),
        // The vendor SDK the PostHog example hands records to. Its traits (session replay, crash
        // reporting, surveys) are off: the example only captures events.
        .package(url: "https://github.com/PostHog/posthog-ios", from: "4.1.2", traits: []),
        // The server example's tracer, which joins each batch's request to the app's trace.
        .package(url: "https://github.com/apple/swift-distributed-tracing", from: "1.7.4"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.8.0"),
        // The store's analytics log what they can't save, and keep their records in a FilePath.
        .package(url: "https://github.com/apple/swift-log", from: "1.17.2"),
        .package(url: "https://github.com/apple/swift-system", from: "1.9.0"),
        // 0.x: its minor releases may break its API.
        .package(url: "https://github.com/nalexn/ViewInspector", .upToNextMinor(from: "0.10.5")),
    ],
    targets: targets
)
