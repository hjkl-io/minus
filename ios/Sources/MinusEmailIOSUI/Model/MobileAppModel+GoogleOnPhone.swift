import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    /// Whether this build can sign in to Google from the phone itself.
    public var canSignInOnPhone: Bool {
        MobileServices.googleClient != nil
    }

    /// The scheme of the address a sign-in returns to: Google's own for an
    /// account kept on this phone, the server's otherwise.
    public var signInCallbackScheme: String {
        if mailOnPhone, let scheme = googleCallbackScheme {
            return scheme
        }
        return SignInHandshake.callbackScheme
    }

    /// Signs in to Google from this phone and keeps the account's mail
    /// here: the phone asks Gmail and Google Calendar itself and no server
    /// takes part.
    public func signInOnPhone(
        authenticate: @MainActor (URL) async throws -> URL
    ) async {
        await signInOnPhone(keepingMailOf: nil, authenticate: authenticate)
    }

    /// The same, for an account already here whose sign-in Google stopped
    /// accepting or that is asked for one more permission: when the same
    /// account signs in, its mail and drafts on the phone stay.
    func signInOnPhone(
        keepingMailOf previous: String?,
        authenticate: @MainActor (URL) async throws -> URL
    ) async {
        guard !isSigningInToGoogle,
              let client = MobileServices.googleClient,
              let tokens = MobileServices.googleTokens(configuration: configuration)
        else { return }
        let attempt = GoogleSignInAttempt()
        guard let page = GoogleOAuth.authorizationURL(
            client: client,
            scopes: GoogleScope.phone,
            challenge: attempt.challenge,
            state: attempt.state,
            loginHint: previous
        ) else { return }
        isSigningInToGoogle = true
        defer { isSigningInToGoogle = false }
        errorMessage = nil

        let grant: GoogleGrant
        do {
            let callback = try await authenticate(page)
            let code = try GoogleOAuth.code(from: callback, state: attempt.state)
            grant = try await tokens.finishSignIn(code: code, verifier: attempt.verifier)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch GoogleSignInError.declined {
            return
        } catch {
            errorMessage = "The Google sign-in did not finish. Try again."
            return
        }
        guard grant.has(GoogleScope.gmailModify) else {
            // Google lets the account untick what is asked for.
            if previous == nil {
                await tokens.clear()
            }
            errorMessage = "Minus needs to read and change your mail. Sign in again and leave that allowed."
            return
        }

        let sameAccount: Bool
        if let previous, let email = grant.email {
            sameAccount = mailOnPhone && email.caseInsensitiveCompare(previous) == .orderedSame
        } else {
            sameAccount = false
        }
        if !sameAccount, alreadyHere(grant.email) {
            // The sign-in just made replaced the one kept for this place.
            await tokens.clear()
            if previous != nil {
                needsReconnect = true
            }
            errorMessage = Self.alreadyHereMessage(grant.email)
            return
        }
        if !sameAccount {
            configuration.demoMode = false
            configuration.demoSeeded = false
            isDemo = false
            await mailbox?.suspend()
            await finishDraftWrites()
            try? await store.reset()
            drafts = []
            didLoadDrafts = false
            threads = []
        }
        configuration.usePhone(email: grant.email)
        accountEmail = grant.email
        mailOnPhone = true
        calendarOnPhone = true
        needsReconnect = false

        startMailbox()
        phase = .ready
        await loadViewer()
        await loadCachedMail()
        await refresh()
    }

    /// Whether the calendar alone can be moved to this phone: only for an
    /// account whose mail a server does.
    public var canUseCalendarOnPhone: Bool {
        !isDemo && !mailOnPhone && MobileServices.googleClient != nil
    }

    /// The scheme of the address Google returns to after that sign-in.
    public var googleCallbackScheme: String? {
        MobileServices.googleClient?.callbackScheme
    }

    /// The account the phone's own Google sign-in belongs to.
    public var calendarOnPhoneAccount: String? {
        calendarOnPhone ? configuration.googleGrant?.email : nil
    }

    /// Signs in to Google from this phone, with no server in between, so the
    /// calendar is read and changed by the phone itself. Mail is not touched.
    public func useCalendarOnPhone(
        authenticate: @MainActor (URL) async throws -> URL
    ) async {
        guard !isDemo, !isSigningInToGoogle,
              let client = MobileServices.googleClient,
              let tokens = MobileServices.googleTokens(configuration: configuration)
        else { return }
        let attempt = GoogleSignInAttempt()
        guard let page = GoogleOAuth.authorizationURL(
            client: client,
            scopes: GoogleScope.calendar,
            challenge: attempt.challenge,
            state: attempt.state,
            loginHint: accountEmail
        ) else { return }
        isSigningInToGoogle = true
        defer { isSigningInToGoogle = false }
        do {
            let callback = try await authenticate(page)
            let code = try GoogleOAuth.code(from: callback, state: attempt.state)
            _ = try await tokens.finishSignIn(code: code, verifier: attempt.verifier)
            calendarOnPhone = true
            await calendar.refresh()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch GoogleSignInError.declined {
            return
        } catch {
            errorMessage = "The Google sign-in on this phone did not finish. Try again."
        }
    }

    /// Forgets the phone's own Google sign-in; the server is asked for the
    /// calendar again.
    public func stopCalendarOnPhone() async {
        guard let tokens = MobileServices.googleTokens(configuration: configuration) else { return }
        await tokens.clear()
        calendarOnPhone = false
        await calendar.refresh()
    }

    /// Signs in with Google again after Google stopped accepting the old
    /// sign-in. The same account keeps its mail and drafts on the phone and
    /// only gets a new session; another account is a sign-in like any other.
    public func reconnect(
        authenticate: @MainActor (URL) async throws -> URL
    ) async {
        if mailOnPhone {
            guard !isReconnecting else { return }
            isReconnecting = true
            defer { isReconnecting = false }
            await signInOnPhone(keepingMailOf: accountEmail, authenticate: authenticate)
            return
        }
        guard !isDemo, !isReconnecting,
              let base = configuration.endpoint.baseURL,
              let graphQL = configuration.endpoint.graphQLURL
        else { return }
        isReconnecting = true
        defer { isReconnecting = false }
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
            needsReconnect = viewer.needsReconnect
            senderAddresses = viewer.sendAs
            await refresh()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch {
            errorMessage = "Reconnecting did not finish. Try again."
        }
    }

    public func startDemo() async {
        errorMessage = nil
        configuration.demoMode = true
        configuration.clearSession()
        isDemo = true
        accountEmail = sampleAccount.email
        accountName = sampleAccount.name
        startMailbox()
        phase = .ready
        await seedDemoIfNeeded()
        await loadCachedMail()
        await refresh()
    }

    public func leaveDemo() async {
        await mailbox?.suspend()
        configuration.clearDemoFlags()
        configuration.clearSession()
        await finishDraftWrites()
        try? await store.reset()
        isDemo = false
        accountEmail = nil
        resetState()
        phase = .signedOut
    }

    /// Removes the session and all cached mail. Unsent messages live only in
    /// the local outbox, so they block sign out instead of disappearing.
    /// Drafts go with the rest.
    public func signOut() async {
        let unsent: Set<OutboxRecord.State> = [.pendingRetract, .releasing, .scheduled, .failed]
        do {
            if try await store.outbox().contains(where: { unsent.contains($0.state) }) {
                errorMessage = "You have unsent messages. Cancel them or let them send before you sign out."
                return
            }
            await mailbox?.suspend()
            await finishDraftWrites()
            try await store.reset()
        } catch {
            errorMessage = "Could not remove cached mail. Try signing out again."
            return
        }
        // While the session still works, so this phone stops getting this
        // account's notifications.
        await unregisterDevice()
        configuration.clearSession()
        resetState()
        phase = .signedOut
    }

    public func saveEndpoint(_ raw: String) async {
        let normalized = MobileEndpoint.normalized(raw)
        guard MobileEndpoint(rawValue: normalized).isValid else {
            errorMessage = "Enter a valid server address."
            return
        }
        configuration.endpointText = normalized
        endpointText = normalized
        guard !isDemo, configuration.sessionToken != nil else { return }
        errorMessage = nil
        startMailbox()
        await refresh()
    }
}
