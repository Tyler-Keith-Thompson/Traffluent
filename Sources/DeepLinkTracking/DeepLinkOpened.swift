public import Events
internal import EventMacros
public import Foundation

/// Someone opened the app through a deep link: what `trackDeepLinks(kinds:_:)` and the scene and
/// application calls of this module track for each link the app receives.
///
/// It holds the link's ``scheme``, ``host`` and ``path``, never its query or fragment, which carry
/// tokens, campaign identifiers and other values no consent covers one by one. Nor does it hold a
/// user and password, before the host or where a host would be, the port, or the parameters of
/// the path's segments (`;jsessionid=…`). An app that wants a campaign parameter tracks it as a
/// typed property of an event of its own. A file URL is never a deep link open:
/// ``init(url:)`` throws ``NotADeepLink`` for one.
///
/// The path is tracked as the link has it, and some links carry a secret there: a sign-in, password
/// reset or invitation universal link such as `https://example.com/reset/9f8a…`. Give the module's
/// calls a closure that renames such routes (`/reset/:token`) or skips them.
///
/// It is `Codable`, so a store keeps it, and its ``schema`` goes in a tracking plan beside the
/// app's own events. It builds on every platform, so a tracking plan or a collector off Apple
/// platforms can name it too.
@_DiscoverableEvent
public struct DeepLinkOpened: Event, Codable, Hashable {
    /// The link's scheme, lowercased: `"myapp"` for a custom scheme, `"https"` for a universal
    /// link. Empty for a URL without one.
    public var scheme: String

    /// The link's host, percent-encoded as the URL has it, then lowercased, escapes included:
    /// `"shop"` in `myapp://Shop/item/42`, `"caf%c3%a9"` in `myapp://caf%C3%A9/x`. `nil` when the
    /// URL has no host or an empty one, as `myapp:/item/42` and `myapp:///item/42` have.
    ///
    /// A host written with characters outside ASCII is encoded as Foundation encodes it, which
    /// differs by platform: `myapp://bücher/x` gives `"xn--bcher-kva"` on Apple platforms (IDNA)
    /// and `"b%c3%bccher"` on Linux.
    public var host: String?

    /// The link's path, percent-encoded as the URL has it: `"/item/42"` in
    /// `myapp://shop/item/42?token=x`, `"/caf%C3%A9"` for `myapp://shop/caf%C3%A9`. Empty when
    /// the URL has none, as `myapp://shop` hasn't. For a URL whose path doesn't start with a slash
    /// (`myapp:item/42`), everything between the scheme and the query: `"item/42"`.
    ///
    /// Each segment's parameters are left out: `/a;jsessionid=ABC123/item` gives `"/a/item"`. So is
    /// a user and password a URL without a host writes before its first segment:
    /// `myapp:ana:secret@shop/item` gives `"shop/item"`, and `mailto:ana@example.com` gives
    /// `"example.com"`.
    public var path: String

    /// The schema of a deep link open: version 1, collected for analytics, with three properties,
    /// the link's scheme, its host, which is optional, and its path.
    public static let schema = EventSchema(
        name: name,
        version: schemaVersion,
        consentCategory: consentCategory,
        properties: [
            EventSchema.Property(name: "scheme", typeName: "String", isOptional: false),
            EventSchema.Property(name: "host", typeName: "String", isOptional: true),
            EventSchema.Property(name: "path", typeName: "String", isOptional: false),
        ]
    )

    /// The event for an open of `url`: its scheme and host, lowercased, and its path, left
    /// percent-encoded as `url` has it, without its query, its fragment, its user and password,
    /// its port or its segments' parameters.
    ///
    /// For `myapp://Shop/item/42;v=2?token=x#reviews`, the event's scheme is `"myapp"`, its host
    /// `"shop"` and its path `"/item/42"`.
    ///
    /// A relative URL is read against its base URL first. A URL `URLComponents` can't read keeps
    /// only its scheme, with no host and an empty path, so no part of it after the scheme is
    /// tracked unread.
    ///
    /// - Parameter url: The URL the app was opened with.
    /// - Throws: ``NotADeepLink`` when `url` is a file URL (scheme `file`, in any case): a document
    ///   the app was asked to open, whose path names the person's own files.
    public init(url: URL) throws(NotADeepLink) {
        // URLComponents rather than URL's own accessors: it splits the path from the query and
        // fragment as RFC 3986 does and gives the percent-encoded parts, where URL's `path`
        // decodes, so a path holding "%3F" would read back as a "?".
        let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let scheme = (components?.scheme ?? url.scheme ?? "").lowercased()
        guard scheme != "file" else { throw NotADeepLink() }
        self.scheme = scheme
        host = components?.encodedHost.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        path = (components?.percentEncodedPath ?? "").withoutCredentialsOrParameters
    }
}

extension String {
    /// The path without a user and password before its first segment, as a URL without a host
    /// can write them (`ana:secret@shop/item` is `shop/item`), and without each segment's
    /// parameters (`/a;jsessionid=ABC123/item` is `/a/item`).
    // Cut by hand on the path's text: Foundation reads neither. A URL with a host has a path that is
    // empty or starts with a slash, so its first segment is empty and the user is already gone.
    // The user is cut first, as a password may hold a ";".
    fileprivate var withoutCredentialsOrParameters: String {
        var segments = split(separator: "/", omittingEmptySubsequences: false)
        if let first = segments.first, let at = first.lastIndex(of: "@") {
            segments[0] = first[first.index(after: at)...]
        }
        return segments.map { $0.prefix { $0 != ";" } }.joined(separator: "/")
    }
}
