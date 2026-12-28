import AuthenticationServices

/// Shows the machine's approval page in the system's sign-in window.
@MainActor
public final class WebAuthorizer: NSObject, T3Authorizer, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor

    public init(anchor: ASPresentationAnchor) { self.anchor = anchor }

    public func authorize(_ begin: @Sendable (URL) async throws -> T3SignIn) async throws -> (T3SignIn, callback: URL) {
        let listener = try await LoopbackListener.start()
        defer { listener.stop() }
        let signIn = try await begin(listener.redirect)
        // The reply reaches the listener, not this session, so the scheme is never used. The
        // session only reports that the user closed the window.
        let closed: @Sendable (URL?, (any Error)?) -> Void = { _, _ in listener.stop() }
        let session = ASWebAuthenticationSession(url: signIn.authorizationURL, callback: .customScheme("horizon-t3"), completionHandler: closed)
        session.presentationContextProvider = self
        guard session.start() else { throw OAuthError.notSupported("The sign-in window could not be opened.") }
        defer { session.cancel() }
        guard let callback = await listener.callback() else { throw CancellationError() }
        return (signIn, callback)
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}
