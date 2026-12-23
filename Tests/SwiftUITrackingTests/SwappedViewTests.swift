// A view `if` or `switch` swaps into a hierarchy already in its window waits for that window as a
// pushed view does; only UIKit platforms wait, so these run in the simulator.
#if canImport(UIKit) && !os(watchOS)
import Events
import SwiftUI
import SwiftUITracking
import Testing
import Trackers
import UIKit
import UIKitTracking

extension SerializedSuites {
    @MainActor
    @Suite("A view swapped into an on-screen hierarchy", .serialized, .timeLimit(.minutes(1)))
    struct SwappedViewTests {
        struct AOpened: Event, Equatable {}

        struct BOpened: Event, Equatable {}

        @Observable
        final class Toggle {
            var showsB = false
        }

        struct IfScreens: View {
            let toggle: Toggle

            var body: some View {
                if toggle.showsB {
                    Text("B").trackScreen("B")
                } else {
                    Text("A").trackScreen("A")
                }
            }
        }

        @Test("A screen if swaps into an on-screen window tracks ScreenViewed each time it is swapped in")
        func ifScreens() async throws {
            let tracker = Tracker()
            var records = tracker.records.makeAsyncIterator()
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.traitOverrides.tracker = tracker
            let toggle = Toggle()
            window.rootViewController = UIHostingController(rootView: IfScreens(toggle: toggle))
            window.isHidden = false
            defer { window.isHidden = true }
            let expected = [ScreenViewed(screen: "A"), ScreenViewed(screen: "B"), ScreenViewed(screen: "A")]

            // Each swap waits for the screen before it to be tracked, so each appearance is one the
            // window already shows: awaited, with the suite's time limit.
            var actual = [try #require(await records.next()?.event as? ScreenViewed)]
            toggle.showsB = true
            actual.append(try #require(await records.next()?.event as? ScreenViewed))
            toggle.showsB = false
            actual.append(try #require(await records.next()?.event as? ScreenViewed))
            await tracker.finish()
            while let record = await records.next() {
                actual.append(try #require(record.event as? ScreenViewed))
            }

            #expect(actual == expected)
        }

        enum Tab {
            case home, search, settings
        }

        @Observable
        final class Selection {
            var tab = Tab.home
        }

        struct SwitchScreens: View {
            let selection: Selection

            var body: some View {
                switch selection.tab {
                case .home: Text("Home").trackScreen("Home")
                case .search: Text("Search").trackScreen("Search")
                case .settings: Text("Settings").trackScreen("Settings")
                }
            }
        }

        struct EnvironmentTabs: View {
            let selection: Selection
            let tracker: Tracker

            var body: some View {
                ZStack {
                    VStack(spacing: 0) {
                        SwitchScreens(selection: selection)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Button("Search") { selection.tab = .search }
                    }
                }
                .tracker(tracker)
            }
        }

        @Test("A screen switch swaps in under a tracker set in the environment tracks ScreenViewed once per selection")
        func environmentTabs() async throws {
            let tracker = Tracker()
            var records = tracker.records.makeAsyncIterator()
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            let selection = Selection()
            window.rootViewController = UIHostingController(rootView: EnvironmentTabs(selection: selection, tracker: tracker))
            window.isHidden = false
            defer { window.isHidden = true }
            let expected = ["Home", "Search", "Settings", "Home"].map { ScreenViewed(screen: $0) }

            var actual = [try #require(await records.next()?.event as? ScreenViewed)]
            for tab in [Tab.search, .settings, .home] {
                selection.tab = tab
                actual.append(try #require(await records.next()?.event as? ScreenViewed))
            }
            await tracker.finish()
            while let record = await records.next() {
                actual.append(try #require(record.event as? ScreenViewed))
            }

            #expect(actual == expected)
        }

        @Test("A screen switch swaps into an on-screen window tracks ScreenViewed once per selection")
        func switchScreens() async throws {
            let tracker = Tracker()
            var records = tracker.records.makeAsyncIterator()
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.traitOverrides.tracker = tracker
            let selection = Selection()
            window.rootViewController = UIHostingController(rootView: SwitchScreens(selection: selection))
            window.isHidden = false
            defer { window.isHidden = true }
            let expected = ["Home", "Search", "Settings", "Home", "Settings"].map { ScreenViewed(screen: $0) }

            var actual = [try #require(await records.next()?.event as? ScreenViewed)]
            for tab in [Tab.search, .settings, .home, .settings] {
                selection.tab = tab
                actual.append(try #require(await records.next()?.event as? ScreenViewed))
            }
            await tracker.finish()
            while let record = await records.next() {
                actual.append(try #require(record.event as? ScreenViewed))
            }

            #expect(actual == expected)
        }

        struct IfAppearances: View {
            let toggle: Toggle

            var body: some View {
                if toggle.showsB {
                    Text("B").trackOnAppear(BOpened())
                } else {
                    Text("A").trackOnAppear(AOpened())
                }
            }
        }

        @Test("A view if swaps into an on-screen window runs trackOnAppear's action once per appearance")
        func ifAppearances() async throws {
            let tracker = Tracker()
            var records = tracker.records.makeAsyncIterator()
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.traitOverrides.tracker = tracker
            let toggle = Toggle()
            window.rootViewController = UIHostingController(rootView: IfAppearances(toggle: toggle))
            window.isHidden = false
            defer { window.isHidden = true }
            let expected = [AOpened.name, BOpened.name, AOpened.name]

            var actual = [try #require(await records.next()).event].map { type(of: $0).name }
            toggle.showsB = true
            actual.append(type(of: try #require(await records.next()).event).name)
            toggle.showsB = false
            actual.append(type(of: try #require(await records.next()).event).name)
            await tracker.finish()
            while let record = await records.next() {
                actual.append(type(of: record.event).name)
            }

            #expect(actual == expected)
        }
    }
}
#endif
