import MinusEmailCore
import Foundation

/// Server address normalization shared by the sign-in screen and the client.
/// Accepts `host:port`, a full origin, or a `/graphql`
/// URL, and prefers https except for loopback development.
public struct MobileEndpoint: Equatable, Sendable {
    public let base: String

    public init(rawValue: String) {
        self.base = Self.normalized(rawValue)
    }

    public static func normalized(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }

        if !value.contains("://") {
            if value.hasPrefix("localhost")
                || value.hasPrefix("127.0.0.1")
                || value.hasPrefix("0.0.0.0")
                || value.hasPrefix("[::1]")
            {
                value = "http://" + value
            } else {
                value = "https://" + value
            }
        }

        while value.hasSuffix("/") {
            value.removeLast()
        }
        if value.hasSuffix("/graphql") {
            value.removeLast("/graphql".count)
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    public var baseURL: URL? {
        guard !base.isEmpty else { return nil }
        return URL(string: base)
    }

    public var graphQLURL: URL? {
        baseURL?.appendingPathComponent("graphql")
    }

    /// Where the server hands out one attachment's content.
    public func attachmentURL(id: String) -> URL? {
        guard !id.isEmpty, !id.contains("/") else { return nil }
        return baseURL?.appendingPathComponent("attachments").appendingPathComponent(id)
    }

    /// Where the server hands out an image a message shows in place, by the
    /// id the message's HTML uses for it (`cid:`).
    public func inlineImageURL(messageID: String, contentID: String) -> URL? {
        guard !messageID.isEmpty, !messageID.contains("/"), !contentID.isEmpty,
              let inline = baseURL?
              .appendingPathComponent("messages")
              .appendingPathComponent(messageID)
              .appendingPathComponent("inline"),
              var components = URLComponents(url: inline, resolvingAgainstBaseURL: false)
        else { return nil }
        components.queryItems = [URLQueryItem(name: "cid", value: contentID)]
        // A plus in a query is read as a space unless it is encoded.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// Where the server says how a message's mailing can be left.
    public func unsubscribeURL(messageID: String) -> URL? {
        guard !messageID.isEmpty, !messageID.contains("/") else { return nil }
        return baseURL?
            .appendingPathComponent("messages")
            .appendingPathComponent(messageID)
            .appendingPathComponent("unsubscribe")
    }

    /// Where a file to send is uploaded. The name it should have rides in
    /// the query, percent-encoded; a plus sign there is a plus sign.
    public func attachmentUploadURL(filename: String) -> URL? {
        guard let uploads = baseURL?
            .appendingPathComponent("attachments")
            .appendingPathComponent("uploads"),
            var components = URLComponents(url: uploads, resolvingAgainstBaseURL: false)
        else { return nil }
        components.queryItems = [URLQueryItem(name: "filename", value: filename)]
        return components.url
    }

    public var isValid: Bool {
        guard let url = baseURL, let host = url.host, !host.isEmpty else { return false }
        return url.scheme == "http" || url.scheme == "https"
    }
}

/// Secret storage is injected so the app uses the Keychain while tests and
/// demo mode use an in-memory store. Secrets are never written to
/// UserDefaults. Each is kept under a name, so every account has its own.
public protocol MobileSecretStore: Sendable {
    func load(_ name: String) throws -> String?
    func save(_ value: String, as name: String) throws
    func clear(_ name: String) throws
}

public extension MobileSecretStore {
    /// The first account's session, under the name it has always had.
    func loadToken() throws -> String? {
        try load(MobileConfiguration.sessionSecret(for: MobileConfiguration.primaryAccount))
    }

    func saveToken(_ token: String) throws {
        try save(token, as: MobileConfiguration.sessionSecret(for: MobileConfiguration.primaryAccount))
    }

    func clearToken() throws {
        try clear(MobileConfiguration.sessionSecret(for: MobileConfiguration.primaryAccount))
    }
}

public final class InMemorySecretStore: MobileSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]

    public init(token: String? = nil) {
        if let token {
            secrets[MobileConfiguration.sessionSecret(for: MobileConfiguration.primaryAccount)] = token
        }
    }

    public func load(_ name: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return secrets[name]
    }

    public func save(_ value: String, as name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets[name] = value
    }

    public func clear(_ name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets[name] = nil
    }
}

/// Who does an account's mail work. See `docs/architecture.md`.
public enum MobileSetup: String, Sendable {
    /// An `minus-sync` server, which the phone has a session with.
    case server
    /// The phone itself, with the account's own Google sign-in.
    case phone
}

/// Local preferences for the app. Everything except the session token
/// is a plain preference; the token stays behind `MobileSecretStore`.
///
/// The phone can hold more than one account. Each has a key; the server
/// address, the session, who is signed in and the sync time are kept per
/// account, and the properties below read and write the current one's. The
/// first account keeps the names everything had before there were accounts,
/// so an install from before then carries on as it was.
public final class MobileConfiguration: @unchecked Sendable {
    public static let defaultEndpoint = "http://127.0.0.1:8080"
    /// The key of the first account on the phone.
    public static let primaryAccount = "primary"

    /// The name an account's session is kept under in the secret store.
    public static func sessionSecret(for accountKey: String) -> String {
        accountKey == primaryAccount ? "session" : "session.\(accountKey)"
    }

    private enum Key {
        static let endpoint = "minus.ios.endpoint"
        static let accountId = "minus.ios.accountId"
        static let accountEmail = "minus.ios.accountEmail"
        static let hasLaunched = "minus.ios.hasLaunched"
        static let lastSyncAt = "minus.ios.lastSyncAt"
        static let demoMode = "minus.ios.demoMode"
        static let demoSeeded = "minus.ios.demoSeeded"
        static let deviceToken = "minus.ios.deviceToken"
        static let notificationsEnabled = "minus.ios.notificationsEnabled"
        static let newestMessageFirst = "minus.ios.newestMessageFirst"
        static let settledBannerID = "minus.ios.settledBannerID"
        static let senderPhotosDisabled = "minus.ios.senderPhotosDisabled"
        static let signatureDisabled = "minus.ios.signatureDisabled"
        static let accounts = "minus.ios.accounts"
        static let currentAccount = "minus.ios.currentAccount"
        static let setup = "minus.ios.setup"

        /// What is kept once per account.
        static let relayKey = "minus.ios.relayKey"
        static let pushViaRelay = "minus.ios.pushViaRelay"
        static let accountName = "minus.ios.accountName"
        static let accountColor = "minus.ios.accountColor"
        static let accountPicture = "minus.ios.accountPicture"
        static let signedInAt = "minus.ios.signedInAt"
        static let hasShownMail = "minus.ios.hasShownMail"
        static let signatures = "minus.ios.signatures"
        static let signatureHTML = "minus.ios.signatureHTML"
        static let perAccount = [
            endpoint, accountId, accountEmail, lastSyncAt, settledBannerID, setup, relayKey, pushViaRelay,
            accountName, accountColor, accountPicture, signedInAt, hasShownMail, signatures,
            signatureHTML,
        ]

        static let inboxPhotoDisabled = "minus.ios.inboxPhotoDisabled"
    }

    /// The name an account's own Google sign-in is kept under: the one made
    /// from this phone, with no server in between.
    public static func googleSecret(for accountKey: String) -> String {
        accountKey == primaryAccount ? "google" : "google.\(accountKey)"
    }

    private let defaults: UserDefaults
    private let secrets: MobileSecretStore
    private let lock = NSLock()
    /// The one account this configuration speaks for, when it is tied to
    /// one. Untied, it speaks for whichever account is the current one.
    private let pinnedAccountKey: String?

    public init(defaults: UserDefaults = .standard, secrets: MobileSecretStore) {
        self.defaults = defaults
        self.secrets = secrets
        self.pinnedAccountKey = nil
    }

    private init(defaults: UserDefaults, secrets: MobileSecretStore, pinnedTo key: String) {
        self.defaults = defaults
        self.secrets = secrets
        self.pinnedAccountKey = key
    }

    /// The same preferences, tied to one account: its per-account values
    /// are that account's whichever account is on screen. Several accounts
    /// can then be at work at once, each through its own.
    public func tied(to accountKey: String) -> MobileConfiguration {
        MobileConfiguration(defaults: defaults, secrets: secrets, pinnedTo: accountKey)
    }

    // MARK: - Accounts

    /// The accounts on the phone, in the order they were added. There is
    /// always at least the first.
    public var accountKeys: [String] {
        let stored = defaults.stringArray(forKey: Key.accounts) ?? []
        return stored.isEmpty ? [Self.primaryAccount] : stored
    }

    /// The account the properties below belong to.
    public var currentAccountKey: String {
        get {
            if let pinnedAccountKey {
                return pinnedAccountKey
            }
            let keys = accountKeys
            if let stored = defaults.string(forKey: Key.currentAccount), keys.contains(stored) {
                return stored
            }
            return keys[0]
        }
        set {
            guard pinnedAccountKey == nil, accountKeys.contains(newValue) else { return }
            defaults.set(newValue, forKey: Key.currentAccount)
        }
    }

    /// The account shown when the app was last used, whatever this
    /// configuration is tied to.
    public var lastShownAccountKey: String {
        let keys = accountKeys
        if let stored = defaults.string(forKey: Key.currentAccount), keys.contains(stored) {
            return stored
        }
        return keys[0]
    }

    /// Remembers which account is on screen.
    public func show(accountKey: String) {
        guard accountKeys.contains(accountKey) else { return }
        defaults.set(accountKey, forKey: Key.currentAccount)
    }

    /// An account's address and setup, read without making it the current
    /// one: what a list of the accounts shows.
    public func email(of accountKey: String) -> String? {
        defaults.string(forKey: Self.name(Key.accountEmail, for: accountKey))
    }

    public func accountId(of accountKey: String) -> String? {
        defaults.string(forKey: Self.name(Key.accountId, for: accountKey))
    }

    /// Makes room for another account and returns its key. It is not made
    /// the current one.
    @discardableResult
    public func addAccount(key: String = UUID().uuidString.lowercased()) -> String {
        var keys = accountKeys
        guard !keys.contains(key) else { return key }
        keys.append(key)
        defaults.set(keys, forKey: Key.accounts)
        return key
    }

    /// Forgets an account: its session and everything kept for it here. The
    /// first account's place stays, so there is always one to sign in to.
    public func removeAccount(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        try? secrets.clear(Self.sessionSecret(for: key))
        try? secrets.clear(Self.googleSecret(for: key))
        for name in Key.perAccount {
            defaults.removeObject(forKey: Self.name(name, for: key))
        }
        var keys = accountKeys
        keys.removeAll { $0 == key }
        if keys.isEmpty {
            defaults.removeObject(forKey: Key.accounts)
        } else {
            defaults.set(keys, forKey: Key.accounts)
        }
    }

    private static func name(_ key: String, for accountKey: String) -> String {
        accountKey == primaryAccount ? key : "\(key).\(accountKey)"
    }

    /// The name a per-account value is kept under for the current account.
    private func scoped(_ key: String) -> String {
        Self.name(key, for: currentAccountKey)
    }

    // MARK: - The current account

    public var endpointText: String {
        get { defaults.string(forKey: scoped(Key.endpoint)) ?? Self.defaultEndpoint }
        set { defaults.set(newValue, forKey: scoped(Key.endpoint)) }
    }

    public var endpoint: MobileEndpoint {
        MobileEndpoint(rawValue: endpointText)
    }

    public var accountId: String? {
        get { defaults.string(forKey: scoped(Key.accountId)) }
        set { defaults.set(newValue, forKey: scoped(Key.accountId)) }
    }

    public var accountEmail: String? {
        get { defaults.string(forKey: scoped(Key.accountEmail)) }
        set { defaults.set(newValue, forKey: scoped(Key.accountEmail)) }
    }

    /// Who does this account's mail work. A server unless the account was
    /// signed in on the phone itself.
    public var setup: MobileSetup {
        get { MobileSetup(rawValue: defaults.string(forKey: scoped(Key.setup)) ?? "") ?? .server }
        set { defaults.set(newValue.rawValue, forKey: scoped(Key.setup)) }
    }

    /// Whether there is an account to show mail for: a session with the
    /// server, or a Google sign-in on this phone that covers mail.
    public var isSignedIn: Bool {
        switch setup {
        case .server: return sessionToken != nil
        case .phone: return googleGrant?.has(GoogleScope.gmailModify) ?? false
        }
    }

    /// Makes the current account one the phone does the mail work for. Its
    /// Google sign-in is already kept; a session with a server is dropped.
    public func usePhone(email: String?) {
        lock.lock()
        defer { lock.unlock() }
        try? secrets.clear(Self.sessionSecret(for: currentAccountKey))
        setup = .phone
        accountId = email?.lowercased()
        accountEmail = email
        hasLaunched = true
        beginFirstLoad()
    }

    public var sessionToken: String? {
        lock.lock()
        defer { lock.unlock() }
        return (try? secrets.load(Self.sessionSecret(for: currentAccountKey))) ?? nil
    }

    public func saveSession(token: String, accountId: String?, email: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        try secrets.save(token, as: Self.sessionSecret(for: currentAccountKey))
        self.accountId = accountId
        accountEmail = email
        hasLaunched = true
        beginFirstLoad()
    }

    public func clearSession() {
        lock.lock()
        defer { lock.unlock() }
        try? secrets.clear(Self.sessionSecret(for: currentAccountKey))
        try? secrets.clear(Self.googleSecret(for: currentAccountKey))
        defaults.removeObject(forKey: scoped(Key.accountId))
        defaults.removeObject(forKey: scoped(Key.accountEmail))
        defaults.removeObject(forKey: scoped(Key.setup))
    }

    /// Where secrets are kept, for what keeps its own beside the session.
    public var secretStore: MobileSecretStore {
        secrets
    }

    /// The name the current account's own Google sign-in is kept under.
    public var googleSecretName: String {
        Self.googleSecret(for: currentAccountKey)
    }

    /// The current account's own Google sign-in on this phone, if it made one.
    public var googleGrant: GoogleGrant? {
        GoogleTokenSource.storedGrant(in: secrets, named: googleSecretName)
    }

    public var hasLaunched: Bool {
        get { defaults.bool(forKey: Key.hasLaunched) }
        set { defaults.set(newValue, forKey: Key.hasLaunched) }
    }

    public var lastSyncAt: Date? {
        get {
            let value = defaults.double(forKey: scoped(Key.lastSyncAt))
            return value > 0 ? Date(timeIntervalSince1970: value) : nil
        }
        set {
            defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: scoped(Key.lastSyncAt))
        }
    }

    // MARK: - How the account looks here

    /// The name the account goes by on this device; nil when it goes by
    /// its address.
    public var accountName: String? {
        get { defaults.string(forKey: scoped(Key.accountName)) }
        set {
            if let name = newValue.flatMap(MobileAccountLook.cleaned) {
                defaults.set(name, forKey: scoped(Key.accountName))
            } else {
                defaults.removeObject(forKey: scoped(Key.accountName))
            }
        }
    }

    /// The account's colour: the one chosen, or the one its place among
    /// the accounts gives it, so that two accounts differ from the start.
    public var accountColor: MobileAccountColor {
        get {
            if let chosen = defaults.string(forKey: scoped(Key.accountColor))
                .flatMap(MobileAccountColor.init(rawValue:)) {
                return chosen
            }
            return .usual(at: accountKeys.firstIndex(of: currentAccountKey) ?? 0)
        }
        set { defaults.set(newValue.rawValue, forKey: scoped(Key.accountColor)) }
    }

    /// Where the account's own picture is, when Google gave one.
    public var accountPicture: String? {
        get { defaults.string(forKey: scoped(Key.accountPicture)) }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: scoped(Key.accountPicture))
            } else {
                defaults.removeObject(forKey: scoped(Key.accountPicture))
            }
        }
    }

    // MARK: - The first mail of a new sign-in

    /// When the account signed in on this device; nil for one that was
    /// here before this was kept.
    public var signedInAt: Date? {
        let value = defaults.double(forKey: scoped(Key.signedInAt))
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// Whether any mail of the account has been on screen since it signed
    /// in.
    public var hasShownMail: Bool {
        get { defaults.bool(forKey: scoped(Key.hasShownMail)) }
        set { defaults.set(newValue, forKey: scoped(Key.hasShownMail)) }
    }

    /// A sign-in just went through: the mailbox has yet to be read.
    private func beginFirstLoad(now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: scoped(Key.signedInAt))
        defaults.set(false, forKey: scoped(Key.hasShownMail))
    }

    /// A photo behind an empty inbox, a new one each week, unless turned
    /// off.
    public var showInboxPhoto: Bool {
        get { !defaults.bool(forKey: Key.inboxPhotoDisabled) }
        set { defaults.set(!newValue, forKey: Key.inboxPhotoDisabled) }
    }

    /// The relay's key for this device, as given to the account's server.
    public var relayKey: String? {
        get { defaults.string(forKey: scoped(Key.relayKey)) }
        set { defaults.set(newValue, forKey: scoped(Key.relayKey)) }
    }

    /// Whether the account's server tells this device through the relay:
    /// then the app says what is new itself when it is woken.
    public var pushViaRelay: Bool {
        get { defaults.bool(forKey: scoped(Key.pushViaRelay)) }
        set { defaults.set(newValue, forKey: scoped(Key.pushViaRelay)) }
    }

    /// Demo mode is a clearly labeled local fixture inbox: no server, no
    /// Postgres, and nothing delivered. It exists so the design review and the
    /// triage/retract flows can run on a device with no account.
    public var demoMode: Bool {
        get { defaults.bool(forKey: Key.demoMode) }
        set { defaults.set(newValue, forKey: Key.demoMode) }
    }

    public var demoSeeded: Bool {
        get { defaults.bool(forKey: Key.demoSeeded) }
        set { defaults.set(newValue, forKey: Key.demoSeeded) }
    }

    public func clearDemoFlags() {
        defaults.set(false, forKey: Key.demoMode)
        defaults.set(false, forKey: Key.demoSeeded)
    }

    /// Threads read oldest to newest unless the user turns this on.
    public var newestMessageFirst: Bool {
        get { defaults.bool(forKey: Key.newestMessageFirst) }
        set { defaults.set(newValue, forKey: Key.newestMessageFirst) }
    }

    /// The send whose result was already shown or dismissed, so it is not
    /// shown again at the next start.
    public var settledBannerID: String? {
        get { defaults.string(forKey: scoped(Key.settledBannerID)) }
        set { defaults.set(newValue, forKey: scoped(Key.settledBannerID)) }
    }

    /// Sender photos come from Gravatar and are on unless turned off.
    public var showSenderPhotos: Bool {
        get { !defaults.bool(forKey: Key.senderPhotosDisabled) }
        set { defaults.set(!newValue, forKey: Key.senderPhotosDisabled) }
    }

    /// The Gmail signature goes under what is written unless turned off.
    public var addSignature: Bool {
        get { !defaults.bool(forKey: Key.signatureDisabled) }
        set { defaults.set(!newValue, forKey: Key.signatureDisabled) }
    }

    /// The signatures written here for the account's addresses, by address
    /// in lower case. An address without one uses Gmail's. An empty one
    /// means the address signs with nothing.
    public var signatures: [String: String] {
        get { (defaults.dictionary(forKey: scoped(Key.signatures)) as? [String: String]) ?? [:] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: scoped(Key.signatures))
            } else {
                defaults.set(newValue, forKey: scoped(Key.signatures))
            }
        }
    }

    /// The same signatures as they were written with formatting, as HTML,
    /// for those that have any.
    public var signatureHTML: [String: String] {
        get { (defaults.dictionary(forKey: scoped(Key.signatureHTML)) as? [String: String]) ?? [:] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: scoped(Key.signatureHTML))
            } else {
                defaults.set(newValue, forKey: scoped(Key.signatureHTML))
            }
        }
    }

    /// Notifications are on unless the user has turned them off in
    /// Settings: the system asks its own permission once an account is
    /// signed in, and that answer is the one that counts.
    public var notificationsEnabled: Bool {
        get { defaults.object(forKey: Key.notificationsEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.notificationsEnabled) }
    }

    /// The last APNs token the system gave this device. It is kept so sign
    /// out can unregister the right token.
    public var pendingDeviceToken: String? {
        get { defaults.string(forKey: Key.deviceToken) }
        set { defaults.set(newValue, forKey: Key.deviceToken) }
    }
}
