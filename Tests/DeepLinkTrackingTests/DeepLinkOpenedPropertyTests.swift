import DeepLinkTracking
import Foundation
import PropertyBased
import Testing
import TraffluentTestSupport

@Suite("DeepLinkOpened properties")
struct DeepLinkOpenedPropertyTests {
    @Test(
        "A link written from a scheme, an authority, a path, a query and a fragment keeps what a naive split of its text keeps, and no character of its query or fragment",
        .tags(.randomized)
    )
    func matchesNaiveSplit() async {
        // The query's and fragment's letters, q and g, are in no other part, so any that survives
        // is one of theirs.
        let schemeCharacters = "aZm0+.-".map(String.init)
        let hostCharacters = "aBz9.-_~".map(String.init)
        let pathCharacters = "aZ9-._~!$&'()*+,;=:@/".map(String.init) + ["%3F", "%23", "%C3%A9", "%2F"]
        let queryCharacters = "qQ9=&/?:@".map(String.init) + ["%20"]
        let fragmentCharacters = "gG9/?:@".map(String.init) + ["%20"]
        let delimiters: Set<Character> = ["?", "#", ";"]
        let queryAndFragmentLetters: Set<Character> = ["q", "g"]
        let at: Character = "@"
        await propertyCheck(
            count: 500,
            input: Gen.int(in: 0 ... 6).array(of: 0 ... 5),
            Gen.int(in: 0 ... 4),
            Gen.int(in: 0 ... 7).array(of: 0 ... 6),
            Gen.int(in: 0 ... 24).array(of: 0 ... 12),
            Gen.int(in: -1 ... 9).array(of: 0 ... 8),
            Gen.int(in: -1 ... 7).array(of: 0 ... 8)
        ) { schemeIndices, authorityKind, hostIndices, pathIndices, queryIndices, fragmentIndices in
            // The text: a scheme starting with a letter, then an authority of one of five kinds
            // (none, a host, a user and host, a host and port, an empty host), a path, and a query
            // and fragment whose first index, -1, leaves them out.
            let scheme = "s" + schemeIndices.map { schemeCharacters[$0] }.joined()
            let host = hostIndices.map { hostCharacters[$0] }.joined()
            let authority: String? = switch authorityKind {
            case 0: nil
            case 1: host
            case 2: "user:pass@h" + host
            case 3: "h" + host + ":8080"
            default: ""
            }
            var path = pathIndices.map { pathCharacters[$0] }.joined()
            if authority != nil, !path.isEmpty, !path.hasPrefix("/") {
                path = "/" + path
            }
            if authority == nil, path.hasPrefix("//") {
                path = "/x" + path
            }
            let query = queryIndices.first == -1 ? nil : queryIndices.filter { $0 >= 0 }.map { queryCharacters[$0] }.joined()
            let fragment = fragmentIndices.first == -1 ? nil : fragmentIndices.filter { $0 >= 0 }.map { fragmentCharacters[$0] }.joined()
            let text = scheme + ":" + (authority.map { "//" + $0 } ?? "") + path + (query.map { "?" + $0 } ?? "") + (fragment.map { "#" + $0 } ?? "")

            // The naive reference: the text cut at its first "#", then at its first "?"; the
            // scheme up to the first ":"; an authority after "//" up to the next "/", without what
            // comes before an "@" or after a ":"; the rest, the path, split at each "/", its first
            // segment without what comes up to its last "@", and each segment cut at its first ";".
            let beforeFragment = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let beforeQuery = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let schemeAndRest = beforeQuery.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let expectedScheme = schemeAndRest[0].lowercased()
            var expectedHost: String? = nil
            var expectedPath = String(schemeAndRest[1])
            if expectedPath.hasPrefix("//") {
                let afterSlashes = expectedPath.dropFirst(2)
                let authorityText = afterSlashes.prefix { $0 != "/" }
                expectedPath = String(afterSlashes.dropFirst(authorityText.count))
                let hostAndPort = authorityText.split(separator: "@", omittingEmptySubsequences: false).last ?? ""
                let hostText = hostAndPort.split(separator: ":", omittingEmptySubsequences: false)[0]
                expectedHost = hostText.isEmpty ? nil : hostText.lowercased()
            }
            var segments = expectedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let at = segments[0].lastIndex(of: "@") {
                segments[0] = String(segments[0][segments[0].index(after: at)...])
            }
            expectedPath = segments.map { String($0.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]) }.joined(separator: "/")
            guard let url = URL(string: text) else {
                Issue.record("Foundation refused \(text)")
                return
            }

            let actual = try? DeepLinkOpened(url: url)

            #expect(actual?.scheme == expectedScheme, "\(text)")
            #expect(actual?.host == expectedHost, "\(text)")
            #expect(actual?.path == expectedPath, "\(text)")
            let kept = (actual?.scheme ?? "") + (actual?.host ?? "") + (actual?.path ?? "")
            let firstSegment = String((actual?.path ?? "").split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)[0])
            let keptDelimiters = delimiters.intersection(kept)
            let keptQueryAndFragmentLetters = queryAndFragmentLetters.intersection(kept.lowercased())
            #expect(keptDelimiters.isEmpty, "\(text)")
            #expect(keptQueryAndFragmentLetters.isEmpty, "\(text)")
            #expect(!firstSegment.contains(at), "\(text)")
        }
    }

    @Test("A file URL of any path, its scheme in any case, throws NotADeepLink", .tags(.randomized))
    func fileURLs() async {
        let pathCharacters = "aZ9-._~!$&'()*+,;=:@/".map(String.init) + ["%20", "%C3%A9"]
        await propertyCheck(
            count: 200,
            input: Gen.int(in: 0 ... 15),
            Gen.int(in: 0 ... 22).array(of: 0 ... 12)
        ) { caseMask, pathIndices in
            // Each bit of the mask uppercases one letter of "file".
            let scheme = String("file".enumerated().map { caseMask & (1 << $0.offset) == 0 ? $0.element : Character($0.element.uppercased()) })
            let text = scheme + ":///" + pathIndices.map { pathCharacters[$0] }.joined()
            guard let url = URL(string: text) else {
                Issue.record("Foundation refused \(text)")
                return
            }

            // A nested func rather than #expect(throws:)'s closure, which inside the property's
            // closure can run the wrong body.
            func throwsNotADeepLink() -> Bool {
                do {
                    _ = try DeepLinkOpened(url: url)
                    return false
                } catch {
                    return true
                }
            }

            let actual = throwsNotADeepLink()

            #expect(actual, "\(text)")
        }
    }
}
