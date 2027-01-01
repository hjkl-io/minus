import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    public func signIn(endpoint: String, token: String) async {
        let normalized = MobileEndpoint.normalized(endpoint)
        guard MobileEndpoint(rawValue: normalized).isValid else {
            errorMessage = "Enter a server address, for example mail.example.com."
            return
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            errorMessage = "The server did not return a session."
            return
        }

        errorMessage = nil
        configuration.endpointText = normalized
        endpointText = normalized
        configuration.demoMode = false
        configuration.demoSeeded = false
        isDemo = false
        await finishDraftWrites()
        try? await store.reset()
        drafts = []
        didLoadDrafts = false

        do {
            try configuration.saveSession(token: trimmedToken, accountId: nil, email: nil)
        } catch {
            errorMessage = "Could not save the session in the Keychain."
            return
        }

        startMailbox()
        phase = .ready
        resumeNotifications()
        await loadViewer()
        await loadCachedMail()
        await refresh()
    }

    /// Browser sign-in. `authenticate` shows the system sign-in sheet and
    /// returns its callback; only that callback can finish this attempt.
    public func signIn(
        endpoint: String,
        authenticate: @MainActor (URL) async throws -> URL
    ) async {
        let server = MobileEndpoint(rawValue: endpoint)
        guard server.isValid, let base = server.baseURL else {
            errorMessage = "Enter a server address, for example mail.example.com."
            return
        }
        let handshake = SignInHandshake()
        do {
            let callback = try await authenticate(handshake.startURL(base: base))
            let token = try await handshake.sessionToken(callback: callback, base: base)
            // Who signed in, before anything of theirs is kept.
            if let graphQL = server.graphQLURL,
               let viewer = try? await GraphQLClient(endpoint: graphQL, token: token)
                   .execute(ViewerQuery.self)
                   .viewer,
               alreadyHere(viewer.email) {
                errorMessage = Self.alreadyHereMessage(viewer.email)
                return
            }
            await signIn(endpoint: endpoint, token: token)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch {
            errorMessage = "Sign-in did not finish. Check the server address and try again."
        }
    }

    /// Runs the Google sign-in again so the account can let Minus see its
    /// calendar. The same account keeps its mail on the phone and only gets
    /// a new session; choosing another account is a sign-in like any other.
    public func grantCalendarAccess(
        authenticate: @MainActor (URL) async throws -> URL
    ) async {
        if mailOnPhone {
            await signInOnPhone(keepingMailOf: accountEmail, authenticate: authenticate)
            await calendar.refresh()
            return
        }
        guard !isDemo,
              let base = configuration.endpoint.baseURL,
              let graphQL = configuration.endpoint.graphQLURL
        else { return }
        let handshake = SignInHandshake()
        do {
            let callback = try await authenticate(handshake.startURL(base: base))
            let token = try await handshake.sessionToken(callback: callback, base: base)
            let viewer = try await GraphQLClient(endpoint: graphQL, token: token)
                .execute(ViewerQuery.self)
                .viewer
            let current = accountEmail ?? configuration.accountEmail
            guard let current, viewer.email.caseInsensitiveCompare(current) == .orderedSame else {
                if alreadyHere(viewer.email) {
                    errorMessage = Self.alreadyHereMessage(viewer.email)
                    return
                }
                await signIn(endpoint: configuration.endpointText, token: token)
                return
            }
            try configuration.saveSession(token: token, accountId: viewer.accountId, email: viewer.email)
            await calendar.refresh()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch {
            errorMessage = "Calendar access was not granted. Try again."
        }
    }
}
