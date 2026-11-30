/// The URL `DeepLinkOpened(url:)` was given is a file URL, which is a document the app was asked
/// to open, not a deep link.
///
/// The system hands an app a file through the same callbacks as a link: "Open in…" and the share
/// sheet through `onOpenURL(perform:)` and `scene(_:openURLContexts:)`, a document opened in the
/// Finder through `application(_:open:)`. Its path names the person's own files, so no deep link
/// open is made of it, and the module's calls skip it.
public struct NotADeepLink: Error, Hashable, Sendable {
    /// The error for a file URL.
    public init() {}
}
