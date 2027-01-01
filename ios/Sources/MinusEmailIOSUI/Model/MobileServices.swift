import MinusEmailCore
import MinusEmailIOS
import Foundation

/// Builds the one mailbox the shell talks to. Demo mode swaps every network
/// port for a local fixture port; the cache, triage, and outbox are the real
/// ones in both cases.
public enum MobileServices {
    /// Where an account's copy of the mail is kept. Each account has its own
    /// file; the first keeps the name the file had before there were accounts.
    public static func databasePath(accountKey: String = MobileConfiguration.primaryAccount) -> String {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Minus", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Minus")

        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let name = accountKey == MobileConfiguration.primaryAccount
            ? "minus-ios.sqlite3"
            : "minus-ios-\(MobileFormatting.safeFilename(accountKey)).sqlite3"
        return directory.appendingPathComponent(name).path
    }

    public static func makeStore(accountKey: String = MobileConfiguration.primaryAccount) -> LocalStore {
        do {
            return try LocalStore(path: databasePath(accountKey: accountKey))
        } catch {
            // The on-disk cache failed, so a temporary store keeps the app
            // usable. A second failure means SQLite itself is unusable.
            return try! LocalStore.inMemory()
        }
    }

    /// The server's push registration calls; nil in demo mode.
    public static func makePushSender(configuration: MobileConfiguration) -> PushSending? {
        guard !configuration.demoMode, let endpoint = configuration.endpoint.graphQLURL else {
            return nil
        }
        return GraphQLClient(
            transport: HTTPGraphQLTransport(
                endpoint: endpoint,
                tokenProvider: { configuration.sessionToken }
            )
        )
    }

    /// The app as Google knows it, when the build carries a client id. Without
    /// one, nothing signs in to Google from the phone.
    public static var googleClient: GoogleClient? {
        (Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String)
            .flatMap(GoogleClient.init(clientID:))
    }

    /// The service that tells a device its mailbox has news, when the
    /// build names one. Without it an account the device reads itself
    /// hears of new mail only when the app is opened.
    public static var relayURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "MinusEmailRelayURL") as? String)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    /// Requests to Google from the phone itself.
    static let googleSend: GoogleHTTPSend = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return GoogleHTTPResponse(
            status: (response as? HTTPURLResponse)?.statusCode ?? 0,
            body: data
        )
    }

    /// The current account's own Google sign-in on this phone.
    static func googleTokens(configuration: MobileConfiguration) -> GoogleTokenSource? {
        guard let client = googleClient else { return nil }
        return GoogleTokenSource(
            client: client,
            secrets: configuration.secretStore,
            secretName: configuration.googleSecretName,
            send: googleSend
        )
    }

    /// Where the phone keeps the files and the scheduled messages of an
    /// account it sends for itself.
    static func phoneOutboxDirectory(accountKey: String) -> URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let name = accountKey == MobileConfiguration.primaryAccount
            ? "PhoneOutbox"
            : "PhoneOutbox-\(MobileFormatting.safeFilename(accountKey))"
        return support
            .appendingPathComponent("Minus", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// Forgets what the phone kept for sending: the account signed out.
    static func removePhoneOutbox(accountKey: String) {
        try? FileManager.default.removeItem(at: phoneOutboxDirectory(accountKey: accountKey))
    }

    /// Who does the mail work for the account the app is signed in to.
    public static func makeBackend(configuration: MobileConfiguration) -> MobileBackend {
        if configuration.demoMode {
            return SampleMobileBackend(
                account: MobileSampleMailbox.account(for: configuration.currentAccountKey)
            )
        }
        if configuration.setup == .phone, let tokens = googleTokens(configuration: configuration) {
            return GoogleMobileBackend(
                account: configuration.currentAccountKey,
                tokens: tokens,
                send: googleSend,
                outbox: PhoneOutbox(directory: phoneOutboxDirectory(accountKey: configuration.currentAccountKey)),
                outgoingFile: { OutgoingFiles.file(id: $0.id) },
                relay: relayURL
            )
        }
        return ServerMobileBackend(configuration: configuration)
    }

    public static func makeMailbox(
        configuration: MobileConfiguration,
        store: LocalStore,
        recorder: LatencyRecorder
    ) -> MobileMailbox {
        let backend = makeBackend(configuration: configuration)
        let accountId = configuration.demoMode
            ? MobileSampleMailbox.account(for: configuration.currentAccountKey).accountId
            : configuration.accountId ?? "unknown"
        let triage = OptimisticTriageController(
            store: store,
            sender: backend.triage,
            recorder: recorder
        )
        let outbound = OutboundController(
            store: store,
            sender: backend.outbound,
            accountId: accountId,
            retractWindow: 5,
            recorder: recorder
        )
        return MobileMailbox(
            store: store,
            source: backend.mail,
            queueSource: backend.queue,
            triage: triage,
            outbound: outbound,
            uploader: backend.uploader,
            recorder: recorder,
            // A server keeps snoozes and wakes them; the phone keeps its own.
            ownsSnoozes: !configuration.demoMode && configuration.setup == .phone,
            filesByLabels: !configuration.demoMode
        )
    }

    public static func makeClient(configuration: MobileConfiguration) -> GraphQLClient {
        let endpoint = configuration.endpoint.graphQLURL
            ?? URL(string: "http://127.0.0.1:8080/graphql")!
        return GraphQLClient(
            transport: HTTPGraphQLTransport(
                endpoint: endpoint,
                tokenProvider: { configuration.sessionToken }
            )
        )
    }
}

/// An `minus-sync` server does the mail work: GraphQL for everything but
/// file content, which goes over plain HTTP with the same session.
struct ServerMobileBackend: MobileBackend {
    let configuration: MobileConfiguration
    private let client: GraphQLClient

    init(configuration: MobileConfiguration) {
        self.configuration = configuration
        self.client = MobileServices.makeClient(configuration: configuration)
    }

    var mail: MobileMailboxSource { client }
    var queue: MobileQueueSource? { client }
    var triage: TriageSending { client }
    var outbound: OutboundSending { client }
    var uploader: MobileAttachmentUploading? { ServerAttachmentUploader(configuration: configuration) }

    /// The phone asks Google itself once the account has signed in to
    /// Google from this phone; until then the server asks for it.
    var calendar: MobileCalendarSource? {
        if configuration.googleGrant != nil,
           let tokens = MobileServices.googleTokens(configuration: configuration) {
            return GoogleCalendarSource(tokens: tokens, send: MobileServices.googleSend)
        }
        return configuration.sessionToken == nil ? nil : client
    }

    var push: PushSending? {
        MobileServices.makePushSender(configuration: configuration)
    }

    /// The server keeps drafts in Gmail on the account's behalf.
    var drafts: DraftSyncing? {
        configuration.sessionToken == nil ? nil : client
    }

    func profile() async throws -> Viewer {
        try await client.execute(ViewerQuery.self).viewer
    }

    func deleteAccount() async throws {
        try await client.deleteAccount()
    }

    func downloadAttachment(id: String) async throws -> URL {
        guard let token = configuration.sessionToken,
              let url = configuration.endpoint.attachmentURL(id: id)
        else { throw URLError(.resourceUnavailable) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (downloaded, response) = try await URLSession.shared.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            try? FileManager.default.removeItem(at: downloaded)
            // The server does not know this id. The caller can read the
            // thread again and ask by the id the attachment has now.
            throw URLError(status == 404 ? .fileDoesNotExist : .badServerResponse)
        }
        return downloaded
    }

    func inlineImage(messageID: String, contentID: String) async throws -> MobileInlineImage {
        guard let token = configuration.sessionToken,
              let url = configuration.endpoint.inlineImageURL(messageID: messageID, contentID: contentID)
        else { throw URLError(.resourceUnavailable) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return MobileInlineImage(data: data, type: http.mimeType ?? "image/png")
    }

    /// The two headers, as the server read them from the mail service. A
    /// server from before it could be asked answers "not found", which is
    /// the same as a message that does not say.
    func unsubscribe(messageID: String) async throws -> MailUnsubscribe? {
        guard let token = configuration.sessionToken,
              let url = configuration.endpoint.unsubscribeURL(messageID: messageID)
        else { throw URLError(.resourceUnavailable) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let headers = try JSONDecoder().decode(UnsubscribeHeaders.self, from: data)
        return MailUnsubscribe(listUnsubscribe: headers.list, listUnsubscribePost: headers.post)
    }

    private struct UnsubscribeHeaders: Decodable {
        let list: String?
        let post: String?
    }
}
