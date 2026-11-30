import CBOR
import DeepLinkTracking
import Events
import Foundation
import Testing

@Suite("DeepLinkOpened")
struct DeepLinkOpenedTests {
    @Test("A link keeps its scheme, host and path, and neither its query nor its fragment")
    func stripsQueryAndFragment() throws {
        let url = try #require(URL(string: "myapp://shop/item/42?token=x#frag"))
        let expectedScheme = "myapp"
        let expectedHost: String? = "shop"
        let expectedPath = "/item/42"
        let query = "token"
        let fragment = "frag"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.scheme == expectedScheme)
        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
        #expect(!"\(actual)".contains(query))
        #expect(!"\(actual)".contains(fragment))
    }

    @Test("A universal link keeps https, its domain and its path")
    func universalLink() throws {
        let url = try #require(URL(string: "https://example.com/products/tote?utm_campaign=fall"))
        let expectedScheme = "https"
        let expectedHost: String? = "example.com"
        let expectedPath = "/products/tote"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.scheme == expectedScheme)
        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
    }

    @Test("A file URL throws NotADeepLink, in any case of its scheme and read against a base")
    func fileURL() throws {
        let document = URL(fileURLWithPath: "/Users/ana/Documents/Medical Report.pdf")
        let uppercase = try #require(URL(string: "FILE:///Users/ana/Documents/report.pdf"))
        let relative = try #require(URL(string: "report.pdf", relativeTo: URL(fileURLWithPath: "/Users/ana/Documents/")))

        #expect(throws: NotADeepLink.self) { try DeepLinkOpened(url: document) }
        #expect(throws: NotADeepLink.self) { try DeepLinkOpened(url: uppercase) }
        #expect(throws: NotADeepLink.self) { try DeepLinkOpened(url: relative) }
    }

    @Test("A scheme that only starts or ends like file's, files: or myfile:, is a deep link")
    func nearFileScheme() throws {
        let files = try #require(URL(string: "files:///x"))
        let myfile = try #require(URL(string: "myfile:///x"))
        let expectedFiles = "files"
        let expectedMyfile = "myfile"

        let actualFiles = try DeepLinkOpened(url: files).scheme
        let actualMyfile = try DeepLinkOpened(url: myfile).scheme

        #expect(actualFiles == expectedFiles)
        #expect(actualMyfile == expectedMyfile)
    }

    @Test("A URL with no host, myapp:/path, has a nil host and keeps its path")
    func noHost() throws {
        let url = try #require(URL(string: "myapp:/item/42?token=x"))
        let expectedHost: String? = nil
        let expectedPath = "/item/42"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
    }

    @Test("An empty host, myapp:///path, is a nil host, as no host is")
    func emptyHost() throws {
        let url = try #require(URL(string: "myapp:///item/42"))
        let expectedHost: String? = nil
        let expectedPath = "/item/42"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
    }

    @Test("A link with no path has an empty one, and one of a lone slash keeps the slash")
    func noPath() throws {
        let bare = try #require(URL(string: "myapp://shop?token=x"))
        let slash = try #require(URL(string: "myapp://shop/#frag"))
        let expectedBare = ""
        let expectedSlash = "/"

        let actualBare = try DeepLinkOpened(url: bare).path
        let actualSlash = try DeepLinkOpened(url: slash).path

        #expect(actualBare == expectedBare)
        #expect(actualSlash == expectedSlash)
    }

    @Test("A path that doesn't start with a slash, myapp:item/42, is everything between the scheme and the query")
    func opaquePath() throws {
        let url = try #require(URL(string: "myapp:item/42?token=x"))
        let expectedHost: String? = nil
        let expectedPath = "item/42"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
    }

    @Test("A user and password before the first segment of a URL without a host are left out, up to the last @")
    func opaqueUserLeftOut() throws {
        let credentials = try #require(URL(string: "myapp:ana:secret@shop/item?x"))
        let mail = try #require(URL(string: "mailto:ana@example.com"))
        let twoAts = try #require(URL(string: "myapp:a@b@c/d"))
        let semicolonInPassword = try #require(URL(string: "myapp:ana;x:secret@shop/item"))
        let expectedCredentials = "shop/item"
        let expectedMail = "example.com"
        let expectedTwoAts = "c/d"
        let expectedSemicolonInPassword = "shop/item"

        let actualCredentials = try DeepLinkOpened(url: credentials).path
        let actualMail = try DeepLinkOpened(url: mail).path
        let actualTwoAts = try DeepLinkOpened(url: twoAts).path
        let actualSemicolonInPassword = try DeepLinkOpened(url: semicolonInPassword).path

        #expect(actualCredentials == expectedCredentials)
        #expect(actualMail == expectedMail)
        #expect(actualTwoAts == expectedTwoAts)
        #expect(actualSemicolonInPassword == expectedSemicolonInPassword)
    }

    @Test("In a URL without a host, an @ in the first segment's parameter is read as the end of a user and password, as one holding a ; would be")
    func atInFirstParameter() throws {
        let url = try #require(URL(string: "myapp:item;p@q/x"))
        let expected = "q/x"

        let actual = try DeepLinkOpened(url: url).path

        #expect(actual == expected)
    }

    @Test("An @ in a later segment, or in the path of a URL with a host, stays")
    func laterAtKept() throws {
        let opaque = try #require(URL(string: "myapp:shop/ana@x"))
        let hosted = try #require(URL(string: "myapp://shop/ana@x/item"))
        let expectedOpaque = "shop/ana@x"
        let expectedHosted = "/ana@x/item"

        let actualOpaque = try DeepLinkOpened(url: opaque).path
        let actualHosted = try DeepLinkOpened(url: hosted).path

        #expect(actualOpaque == expectedOpaque)
        #expect(actualHosted == expectedHosted)
    }

    @Test("Each path segment's parameters are left out, and an encoded ; is no parameter")
    func parametersLeftOut() throws {
        let session = try #require(URL(string: "myapp://shop/a;jsessionid=ABC123/item;v=1"))
        let lone = try #require(URL(string: "myapp://shop/;x"))
        let opaque = try #require(URL(string: "myapp:;x/y"))
        let encoded = try #require(URL(string: "myapp://shop/a%3Bb"))
        let expectedSession = "/a/item"
        let expectedLone = "/"
        let expectedOpaque = "/y"
        let expectedEncoded = "/a%3Bb"

        let actualSession = try DeepLinkOpened(url: session).path
        let actualLone = try DeepLinkOpened(url: lone).path
        let actualOpaque = try DeepLinkOpened(url: opaque).path
        let actualEncoded = try DeepLinkOpened(url: encoded).path

        #expect(actualSession == expectedSession)
        #expect(actualLone == expectedLone)
        #expect(actualOpaque == expectedOpaque)
        #expect(actualEncoded == expectedEncoded)
    }

    @Test("The scheme and host are lowercased, and the path keeps its case")
    func lowercased() throws {
        let url = try #require(URL(string: "MyApp://Shop/Item/42"))
        let expectedScheme = "myapp"
        let expectedHost: String? = "shop"
        let expectedPath = "/Item/42"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.scheme == expectedScheme)
        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
    }

    @Test("A percent-encoded host stays encoded, its escapes lowercased")
    func encodedHost() throws {
        let url = try #require(URL(string: "myapp://caf%C3%A9/x"))
        let expected: String? = "caf%c3%a9"

        let actual = try DeepLinkOpened(url: url).host

        #expect(actual == expected)
    }

    @Test("A host outside ASCII is encoded as the platform's Foundation encodes it: IDNA on Apple platforms, percent-escapes on Linux")
    func internationalHost() throws {
        let url = try #require(URL(string: "myapp://bücher/x"))
        #if canImport(Darwin)
        let expected: String? = "xn--bcher-kva"
        #else
        let expected: String? = "b%c3%bccher"
        #endif

        let actual = try DeepLinkOpened(url: url).host

        #expect(actual == expected)
    }

    @Test("The user, password and port around the host are left out")
    func userAndPortLeftOut() throws {
        let url = try #require(URL(string: "myapp://ana:secret@shop:8080/item"))
        let expectedHost: String? = "shop"
        let user = "ana"
        let password = "secret"
        let port = "8080"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.host == expectedHost)
        #expect(!"\(actual)".contains(user))
        #expect(!"\(actual)".contains(password))
        #expect(!"\(actual)".contains(port))
    }

    @Test("The path stays percent-encoded as the URL has it, so an encoded ? or # is not a query or fragment")
    func percentEncodedPath() throws {
        let url = try #require(URL(string: "myapp://shop/caf%C3%A9/a%3Fb%23c?token=x"))
        let expected = "/caf%C3%A9/a%3Fb%23c"

        let actual = try DeepLinkOpened(url: url).path

        #expect(actual == expected)
    }

    @Test("A relative URL is read against its base URL")
    func relativeURL() throws {
        let base = try #require(URL(string: "myapp://shop/items/"))
        let url = try #require(URL(string: "42?token=x", relativeTo: base))
        let expectedHost: String? = "shop"
        let expectedPath = "/items/42"

        let actual = try DeepLinkOpened(url: url)

        #expect(actual.host == expectedHost)
        #expect(actual.path == expectedPath)
    }

    @Test("A link open's CBOR decodes to the same open, its nil host left out")
    func roundTrip() throws {
        let opened = try DeepLinkOpened(url: try #require(URL(string: "myapp:/item/42")))
        let expectedBytes = CBOR.map([.textString("path"): .textString("/item/42"), .textString("scheme"): .textString("myapp")]).encode()

        let actualBytes = try CBOREncoder().encode(opened)
        let actual = try CBORDecoder().decode(DeepLinkOpened.self, from: actualBytes)

        #expect(actualBytes == expectedBytes)
        #expect(actual == opened)
    }

    @Test("A map holding a scheme but no path doesn't decode: keyNotFound names path")
    func truncated() {
        let bytes = CBOR.map([.textString("scheme"): .textString("myapp")]).encode()
        let expectedKey = "path"

        let error = #expect(throws: DecodingError.self) {
            try CBORDecoder().decode(DeepLinkOpened.self, from: bytes)
        }

        guard case .keyNotFound(let key, _) = error else {
            Issue.record("Expected keyNotFound, got \(String(describing: error))")
            return
        }
        #expect(key.stringValue == expectedKey)
    }

    @Test("Its schema names the event, version 1 for analytics, with the scheme and path required Strings and the host optional")
    func schema() {
        let expected = EventSchema(
            name: "DeepLinkOpened",
            version: 1,
            consentCategory: .analytics,
            properties: [
                EventSchema.Property(name: "scheme", typeName: "String", isOptional: false),
                EventSchema.Property(name: "host", typeName: "String", isOptional: true),
                EventSchema.Property(name: "path", typeName: "String", isOptional: false),
            ]
        )

        let actual = DeepLinkOpened.schema

        #expect(actual == expected)
    }
}
