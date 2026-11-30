// Real link opens, through XCUIDevice's system.open(_:), of the app in App/: SwiftUI hands links to
// `onOpenURL` only in a scene it manages, and no test inside an app can open one there. Not
// XCUIApplication's open(_:), which launches the app again for each link.
//
// The app shows each DeepLinkOpened its tracker publishes in the label "log", one "scheme host
// path" entry each, joined by " | ", in order, and the links its own `onOpenURL` got in the label
// "opened". A test that pins what isn't tracked waits for the app's own handler to get that link,
// then taps "Sentinel", which tracks "traffluentdeeplinks sentinel -" by hand, and waits for the
// log to show the sentinel alone: had the link been tracked, it would come before.
import Foundation
import Testing
import XCTest

@MainActor
@Suite("trackDeepLinks, with real link opens", .serialized, .timeLimit(.minutes(5)))
struct DeepLinkTrackingUITests {
    @Test("A link opened in the app tracks DeepLinkOpened without its query, fragment or parameters, and the app's own onOpenURL still gets the whole link")
    func link() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-closure", "default"]
        app.launch()
        let url = try #require(URL(string: "traffluentdeeplinks://Shop/item/42;v=2?token=x#reviews"))
        let expected = "traffluentdeeplinks shop /item/42"
        let expectedOpened = "traffluentdeeplinks://Shop/item/42;v=2?token=x#reviews"
        let expectedCallSite = "call site matches"

        XCUIDevice.shared.system.open(url)

        let log = app.staticTexts["log"].firstMatch
        let opened = app.staticTexts["opened"].firstMatch
        _ = log.wait(for: \.label, toEqual: expected, timeout: 10)
        _ = opened.wait(for: \.label, toEqual: expectedOpened, timeout: 10)
        let actual = log.label
        let actualOpened = opened.label
        let actualCallSite = app.staticTexts["callsite"].firstMatch.label
        #expect(actual == expected)
        #expect(actualOpened == expectedOpened)
        #expect(actualCallSite == expectedCallSite)
    }

    @Test("Each link opened tracks again, in the order opened")
    func links() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-closure", "default"]
        app.launch()
        let first = try #require(URL(string: "traffluentdeeplinks://shop/item/1"))
        let second = try #require(URL(string: "traffluentdeeplinks:item/2"))
        let expected = "traffluentdeeplinks shop /item/1 | traffluentdeeplinks - item/2"

        XCUIDevice.shared.system.open(first)
        let log = app.staticTexts["log"].firstMatch
        _ = log.wait(for: \.label, toEqual: "traffluentdeeplinks shop /item/1", timeout: 10)
        XCUIDevice.shared.system.open(second)

        _ = log.wait(for: \.label, toEqual: expected, timeout: 10)
        let actual = log.label
        #expect(actual == expected)
    }

    @Test("The Automatic Tracking article's closure skips a debug link and renames a password reset link's token")
    func articleClosure() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-closure", "article"]
        app.launch()
        let debug = try #require(URL(string: "traffluentdeeplinks://debug/menu"))
        let reset = try #require(URL(string: "traffluentdeeplinks://account/reset/9f8a7b6c"))
        let expected = "traffluentdeeplinks account /reset/:token"
        let expectedOpened = "traffluentdeeplinks://debug/menu | traffluentdeeplinks://account/reset/9f8a7b6c"

        XCUIDevice.shared.system.open(debug)
        let opened = app.staticTexts["opened"].firstMatch
        _ = opened.wait(for: \.label, toEqual: "traffluentdeeplinks://debug/menu", timeout: 10)
        XCUIDevice.shared.system.open(reset)

        let log = app.staticTexts["log"].firstMatch
        _ = log.wait(for: \.label, toEqual: expected, timeout: 10)
        _ = opened.wait(for: \.label, toEqual: expectedOpened, timeout: 10)
        let actual = log.label
        let actualOpened = opened.label
        #expect(actual == expected)
        #expect(actualOpened == expectedOpened)
    }

    @Test("Turning the kinds off at run time tracks nothing while the app's own handler still runs, keeps the view's state and runs no onAppear again, and turning them on tracks again")
    func toggling() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-closure", "default"]
        app.launch()
        let untracked = try #require(URL(string: "traffluentdeeplinks://shop/untracked"))
        let tracked = try #require(URL(string: "traffluentdeeplinks://shop/tracked"))
        let expected = "traffluentdeeplinks sentinel - | traffluentdeeplinks shop /tracked"
        let expectedOpened = "traffluentdeeplinks://shop/untracked | traffluentdeeplinks://shop/tracked"
        let expectedTaps = "taps 1"
        let expectedAppearances = "appearances 1"

        app.buttons["Count"].tap()
        app.buttons["Toggle tracking"].tap()
        _ = app.staticTexts["tracking"].firstMatch.wait(for: \.label, toEqual: "not tracking", timeout: 10)
        XCUIDevice.shared.system.open(untracked)
        let opened = app.staticTexts["opened"].firstMatch
        _ = opened.wait(for: \.label, toEqual: "traffluentdeeplinks://shop/untracked", timeout: 10)
        app.buttons["Sentinel"].tap()
        let log = app.staticTexts["log"].firstMatch
        _ = log.wait(for: \.label, toEqual: "traffluentdeeplinks sentinel -", timeout: 10)
        app.buttons["Toggle tracking"].tap()
        _ = app.staticTexts["tracking"].firstMatch.wait(for: \.label, toEqual: "tracking", timeout: 10)
        XCUIDevice.shared.system.open(tracked)

        _ = log.wait(for: \.label, toEqual: expected, timeout: 10)
        _ = opened.wait(for: \.label, toEqual: expectedOpened, timeout: 10)
        let actual = log.label
        let actualOpened = opened.label
        let actualTaps = app.staticTexts["taps"].firstMatch.label
        let actualAppearances = app.staticTexts["appearances"].firstMatch.label
        #expect(actual == expected)
        #expect(actualOpened == expectedOpened)
        #expect(actualTaps == expectedTaps)
        #expect(actualAppearances == expectedAppearances)
    }

    @Test("A document opened in the app, a file URL, tracks nothing, though the app's own handler gets it")
    func fileURL() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-closure", "default"]
        app.launch()
        let document = FileManager.default.temporaryDirectory.appending(path: "Medical Report.txt")
        try Data("report".utf8).write(to: document)
        let expected = "traffluentdeeplinks sentinel -"
        let expectedOpened = "file Medical Report.txt"

        app.open(document)
        let opened = app.staticTexts["opened"].firstMatch
        _ = opened.wait(for: \.label, toEqual: expectedOpened, timeout: 10)
        app.buttons["Sentinel"].tap()

        let log = app.staticTexts["log"].firstMatch
        _ = log.wait(for: \.label, toEqual: expected, timeout: 10)
        let actual = log.label
        let actualOpened = opened.label
        #expect(actual == expected)
        #expect(actualOpened == expectedOpened)
    }
}
