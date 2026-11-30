# Planted bugs for DeepLinkTracking; run with `just mutate DeepLinkTracking`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/DeepLinkTracking/<file> (or `nth=` picks one), and mode="stmt" replaces whole statements
# rather than an expression. Every mutant must be caught; one that survives needs a test, or a
# note here saying why it is equivalent to the original.
#
# DeepLinkTrackingTests runs on the Mac through SwiftPM, where the event, the shared tracking and
# NSApplication's calls are compiled, and in the iOS simulator through Bazel (SIMULATOR_TESTS),
# where UIScene's are: a mutant in UIScene+TrackDeepLinks.swift survives the Mac run, as that file
# is left out there, and is caught in the simulator.
#
# SWIFTUI_MUTANTS plant bugs in the SwiftUI modifier, which only a link SwiftUI opens in a scene it
# manages reaches: the UI tests in Tests/DeepLinkTrackingUITests (a hand-written ios_ui_test,
# outside SwiftPM). `just mutate` builds SwiftPM test bundles on the Mac, where SwiftUI's handlers
# get no links, so these are planted one at a time in the tree, as `new` in place of `old`, and
# caught by a failing `bazel test //Tests/DeepLinkTrackingUITests`.
#
# Known equivalent mutants (left out, as they would survive by design):
# - `file:` swapped for `fileID:` in a call site: in the Swift 6 language mode `#file` is `#fileID`.
# - The fallbacks for a URL URLComponents can't read (`url.scheme` for the scheme, `""` for the
#   path) changed: every URL Foundation makes from text is one URLComponents reads, so no test can
#   reach them; they hold the rule that nothing after the scheme is tracked unread.
# - The order of a URL context set (`<` made `>` in UIScene's `trackDeepLinks`), and the spellings
#   that take `UIOpenURLContext`s and `UIScene.ConnectionOptions`: neither type has a public
#   initializer, so no test can make one. They map to URLs and share the tracking the URL spelling's
#   tests reach.
#
# Not equivalent, but out of the tests' reach (left out):
# - The modifier's activity type made the browsing-web one whatever its kinds
#   (`browsingWebActivityType`), and its activity handler's body: only a universal link arrives as
#   a browsing-web activity, and the simulator opens one only for a domain whose
#   apple-app-site-association file the app's entitlements name, served over https. The handler
#   shares the activity check and the tracking that UIScene's and NSApplication's tests reach.

TESTS = ["DeepLinkTrackingTests"]

E = "DeepLinkOpened.swift"
T = "Tracker+TrackDeepLink.swift"
U = "UIScene+TrackDeepLinks.swift"
A = "NSApplication+TrackDeepLinks.swift"

# NSApplication's loop over its URLs, whole.
LOOP = "        for url in urls {\n            tracker.trackDeepLink(url, at: callSite, deepLinkOpened)\n        }"
# UIScene's tracking of one URL, in the URL spelling (the first) and the activity one.
SCENE_TRACK = "deepLinkTracker.trackDeepLink(url, at: SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column), deepLinkOpened)"

V = "View+TrackDeepLinks.swift"

MUTANTS = [
    # The event: what is kept of a URL.
    Mutant("schemecase", E, '(components?.scheme ?? url.scheme ?? "").lowercased()', '(components?.scheme ?? url.scheme ?? "")'),
    Mutant("filetracked", E, 'scheme != "file"', "true"),
    Mutant("emptyhostkept", E, "$0.isEmpty ? nil : $0.lowercased()", "$0.lowercased()"),
    Mutant("hostcase", E, "$0.isEmpty ? nil : $0.lowercased()", "$0.isEmpty ? nil : $0"),
    Mutant("hostdecoded", E, "components?.encodedHost", "components?.host"),
    Mutant("pathdecoded", E, "components?.percentEncodedPath", "components?.path"),
    Mutant("pathwithquery", E, "components?.percentEncodedPath", 'components.map { $0.percentEncodedPath + ($0.percentEncodedQuery.map { "?" + $0 } ?? "") }'),
    Mutant("unresolved", E, "true", "false", nth=1),  # resolvingAgainstBaseURL's
    Mutant("userkept", E, "            segments[0] = first[first.index(after: at)...]", "            _ = (first, at)", mode="stmt"),
    Mutant("userfirstat", E, 'first.lastIndex(of: "@")', 'first.firstIndex(of: "@")'),
    Mutant("parameterskept", E, '$0.prefix { $0 != ";" }', "$0"),
    Mutant("schemaversion", E, "schemaVersion", "2"),
    Mutant("schemahostrequired", E, 'EventSchema.Property(name: "host", typeName: "String", isOptional: true)', 'EventSchema.Property(name: "host", typeName: "String", isOptional: false)'),
    # The shared tracking.
    Mutant("skipignored", T, "try? deepLinkOpened(url)", "(try? deepLinkOpened(url)) ?? (try? DeepLinkOpened(url: url))"),
    Mutant("sitemoved", T, "callSite.line", "callSite.line + 1"),
    Mutant("anyactivity", T, "activityType == NSUserActivityTypeBrowsingWeb ? webpageURL : nil", "webpageURL"),
    # UIScene's (the simulator).
    Mutant("scenetrackerignored", U, "(self as? UIWindowScene)?.traitCollection.tracker ?? .viewDefault", "Tracker.viewDefault"),
    Mutant("sceneactivityunread", U, "userActivity.deepLinkURL", "userActivity.webpageURL"),
    Mutant("sceneclosureignored", U, "        " + SCENE_TRACK, "        " + SCENE_TRACK.replace(", deepLinkOpened)", ") { try DeepLinkOpened(url: $0) }"), mode="stmt", nth=0),
    # NSApplication's.
    Mutant("apptrackerignored", A, "(delegate as? TrackerProviding)?.tracker ?? .viewDefault", "Tracker.viewDefault"),
    Mutant("appfirstonly", A, LOOP, "        for url in urls.prefix(1) { tracker.trackDeepLink(url, at: callSite, deepLinkOpened) }", mode="stmt"),
    Mutant("appreversed", A, LOOP, "        for url in urls.reversed() { tracker.trackDeepLink(url, at: callSite, deepLinkOpened) }", mode="stmt"),
    Mutant("appclosureignored", A, "            tracker.trackDeepLink(url, at: callSite, deepLinkOpened)", "            tracker.trackDeepLink(url, at: callSite) { try DeepLinkOpened(url: $0) }", mode="stmt"),
    Mutant("appactivityunread", A, "userActivity.deepLinkURL", "userActivity.webpageURL"),
    Mutant("appsitemoved", A, "SourceLocation(file: file, fileID: fileID, function: function, line: line, column: column)", "SourceLocation(file: file, fileID: fileID, function: function, line: line + 1, column: column)", nth=0),
]

# The SwiftUI modifier's, planted by hand and caught by `bazel test //Tests/DeepLinkTrackingUITests`.
SWIFTUI_MUTANTS = [
    Mutant("openurlunchecked", V, "                guard kinds.contains(.openURL) else { return }\n", "                _ = kinds\n"),
    Mutant("identityreset", V, "        content\n", "        content.id(kinds)\n"),
    Mutant("trackerignored", V, "            .onOpenURL { [kinds, tracker, callSite, deepLinkOpened] url in", "            .onOpenURL { [kinds, callSite, deepLinkOpened] url in\n                let tracker = Tracker.viewDefault"),
    Mutant("closureignored", V, "                tracker.trackDeepLink(url, at: callSite, deepLinkOpened)\n            }\n            .onContinueUserActivity", "                tracker.trackDeepLink(url, at: callSite) { _ = deepLinkOpened; return try DeepLinkOpened(url: $0) }\n            }\n            .onContinueUserActivity"),
    Mutant("modifiersitemoved", V, "line: line, column: column)", "line: line + 1, column: column)"),
]
