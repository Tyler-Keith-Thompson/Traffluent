// DeepLinkOpened(url:) on URL text, against a model. Each input is a sequence of URLs, each either
// built from parts or arbitrary text.
//
// Built: a scheme (letters of its own, or "file" in any case), then an authority or none (a host,
// a user and password before it, a port after it, or an empty host), a path of segments, each
// with parameters or not and the first with a user and password before it, a query and a
// fragment. Each part draws from letters no other part has (a user's and password's u and w, a
// parameter's k, a query's q, a fragment's g), so a letter that survives names the part it came
// from. The model is a naive split of the text: the event's scheme, host and path are the model's,
// a file URL throws NotADeepLink, and none of those letters survive.
//
// Arbitrary: any bytes as text. Whatever URL Foundation makes of it, DeepLinkOpened(url:) throws
// exactly when its scheme is file's, and otherwise keeps no "?", "#" or ";" in its path and no
// "@" in the path's first segment or in its host.

import DeepLinkTracking
import Foundation
import FuzzSupport

let schemeLetters: [String] = "sabZ09+.-".map(String.init)
let hostLetters: [String] = "hacZ9.-_~".map(String.init)
let userLetters: [String] = "uwU9-._~!$&'()*+,;=:".map(String.init)
let segmentLetters: [String] = "abcZ9-._~!$&'()*+,=:@".map(String.init) + ["%3F", "%23", "%C3%A9", "%2F", "%40"]
let parameterLetters: [String] = "kK9=,;@".map(String.init)
let queryLetters: [String] = "qQ9=&/?:@".map(String.init) + ["%20"]
let fragmentLetters: [String] = "gG9/?:@".map(String.init) + ["%20"]

extension FuzzInput {
    /// Up to `maximum` of `letters`, joined.
    mutating func text(of letters: [String], upTo maximum: Int) -> String {
        (0 ..< int(in: 0 ... maximum)).map { _ in letters[int(below: letters.count)] }.joined()
    }
}

/// What a naive split of `text` keeps: the scheme up to the first ":", lowercased; after "//", an
/// authority up to the next "/", its host after its last "@" and before its ":", lowercased, nil
/// when empty; and the rest, cut at the first "?" or "#", as the path, its first segment after its
/// last "@" and each segment before its first ";".
func model(_ text: String) -> (scheme: String, host: String?, path: String) {
    let beforeFragment = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
    let beforeQuery = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
    let schemeAndRest = beforeQuery.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    var host: String? = nil
    var path = String(schemeAndRest[1])
    if path.hasPrefix("//") {
        let afterSlashes = path.dropFirst(2)
        let authority = afterSlashes.prefix { $0 != "/" }
        path = String(afterSlashes.dropFirst(authority.count))
        let hostAndPort = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? ""
        let hostText = hostAndPort.split(separator: ":", omittingEmptySubsequences: false)[0]
        host = hostText.isEmpty ? nil : hostText.lowercased()
    }
    var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    if let at = segments[0].lastIndex(of: "@") {
        segments[0] = String(segments[0][segments[0].index(after: at)...])
    }
    path = segments.map { String($0.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]) }.joined(separator: "/")
    return (schemeAndRest[0].lowercased(), host, path)
}

/// A URL's text built from parts, and whether its scheme is file's.
func built(_ input: inout FuzzInput) -> (text: String, isFile: Bool) {
    let isFile = input.int(below: 8) == 0
    let scheme = isFile
        ? String("file".map { input.int(below: 2) == 0 ? $0 : Character($0.uppercased()) })
        : "s" + input.text(of: schemeLetters, upTo: 4)
    let host = input.text(of: hostLetters, upTo: 5)
    let user = input.text(of: userLetters, upTo: 6)
    let authority: String? = switch input.int(below: 5) {
    case 0: nil
    case 1: host
    case 2: user + "@h" + host
    case 3: "h" + host + ":" + String(input.int(in: 0 ... 99))
    default: ""
    }
    // A path that starts with a slash, or one that doesn't, which only a URL without an authority
    // has, and whose first segment may then hold a user and password.
    let isRooted = authority != nil || input.int(below: 2) == 0
    var segments: [String] = []
    for index in 0 ..< input.int(in: 0 ... 4) {
        var segment = input.text(of: segmentLetters, upTo: 4)
        if index == 0, !isRooted, input.int(below: 2) == 0 {
            segment = user + "@" + segment
        }
        if input.int(below: 3) == 0 {
            // No "@" in a parameter of a rootless path's first segment: `s:seg;p@q` reads as a user
            // and password ("seg;p") before "q", and the rule cuts at the last "@" first, so that a
            // password holding a ";" never survives.
            let letters = index == 0 && !isRooted ? parameterLetters.filter { $0 != "@" } : parameterLetters
            segment += ";" + input.text(of: letters, upTo: 5)
        }
        segments.append(segment)
    }
    var path = (isRooted && !segments.isEmpty ? "/" : "") + segments.joined(separator: "/")
    if authority == nil, path.hasPrefix("//") {
        path = "/x" + path
    }
    let query = input.int(below: 2) == 0 ? "" : "?" + input.text(of: queryLetters, upTo: 6)
    let fragment = input.int(below: 2) == 0 ? "" : "#" + input.text(of: fragmentLetters, upTo: 6)
    return (scheme + ":" + (authority.map { "//" + $0 } ?? "") + path + query + fragment, isFile)
}

@main
enum FuzzDeepLinkTracking {
    static func main() {
        runFuzzer { input in
            while !input.isEmpty {
                if input.int(below: 4) == 0 {
                    // Arbitrary text: up to 40 bytes, read as UTF-8, repairing what isn't.
                    let bytes = (0 ..< input.int(in: 0 ... 40)).map { _ in UInt8(input.byte()) }
                    let text = String(decoding: bytes, as: UTF8.self)
                    guard let url = URL(string: text) else { continue }
                    let isFile = (URLComponents(url: url, resolvingAgainstBaseURL: true)?.scheme ?? url.scheme)?.lowercased() == "file"
                    do {
                        let opened = try DeepLinkOpened(url: url)
                        check(!isFile, "\(text): a file URL made \(opened)")
                        let firstSegment = opened.path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)[0]
                        check(!opened.path.contains("?") && !opened.path.contains("#") && !opened.path.contains(";"), "\(text): path \(opened.path)")
                        check(!firstSegment.contains("@"), "\(text): path \(opened.path)")
                        check(!(opened.host ?? "").contains("@"), "\(text): host \(opened.host ?? "")")
                        check(opened.scheme == opened.scheme.lowercased(), "\(text): scheme \(opened.scheme)")
                        check(opened.host.map { $0 == $0.lowercased() && !$0.isEmpty } ?? true, "\(text): host \(opened.host ?? "")")
                    } catch {
                        check(isFile, "\(text): threw for a URL that isn't a file URL")
                    }
                    continue
                }
                let (text, isFile) = built(&input)
                guard let url = URL(string: text) else {
                    check(false, "Foundation refused \(text)")
                    return
                }
                do {
                    let opened = try DeepLinkOpened(url: url)
                    let expected = model(text)
                    check(!isFile, "\(text): a file URL made \(opened)")
                    check(opened.scheme == expected.scheme, "\(text): scheme \(opened.scheme), expected \(expected.scheme)")
                    check(opened.host == expected.host, "\(text): host \(opened.host ?? "nil"), expected \(expected.host ?? "nil")")
                    check(opened.path == expected.path, "\(text): path \(opened.path), expected \(expected.path)")
                    let kept = (opened.scheme + (opened.host ?? "") + opened.path).lowercased()
                    for letter in "uwkqg" {
                        check(!kept.contains(letter), "\(text): \(letter) survived in \(opened)")
                    }
                } catch {
                    check(isFile, "\(text): threw for a URL that isn't a file URL")
                }
            }
        }
    }
}
