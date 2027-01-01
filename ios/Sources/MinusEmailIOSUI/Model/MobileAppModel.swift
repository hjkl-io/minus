import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

/// One account's state in the app. It owns no networking itself: every read and write
/// goes through `MobileMailbox`, which wraps the shared sync/cache core.
@MainActor
public final class MobileAppModel: ObservableObject {
    public enum Phase: Equatable {
        case launching
        case signedOut
        case ready
    }

    struct PendingInlineReply {
        let threadID: String
        let text: String
        let html: String?
        let all: Bool
    }

    enum DraftWrite: Sendable {
        case save(SavedDraft)
        case delete(String)
    }

    // MARK: - Published state

    @Published public internal(set) var phase: Phase = .launching
    @Published public internal(set) var threads: [ThreadSummary] = []
    @Published public internal(set) var unreadCount = 0 {
        didSet { updateBadge() }
    }
    /// The addresses this account may send from; empty until the server says.
    @Published public internal(set) var senderAddresses: [SendAsAddress] = []
    /// The signatures written on this device for the account's addresses.
    @Published public internal(set) var ownSignatures: [String: String] = [:]
    /// The same signatures with their formatting, as HTML.
    var ownSignatureHTML: [String: String] = [:]
    /// True when Google no longer accepts the account's sign-in: no mail
    /// arrives or sends until the person signs in with Google again.
    @Published public internal(set) var needsReconnect = false
    /// Whether the calendar is asked of Google by this phone itself.
    @Published public internal(set) var calendarOnPhone = false
    /// Whether the phone does the mail work itself, with no server.
    @Published public internal(set) var mailOnPhone = false
    @Published public internal(set) var isSigningInToGoogle = false
    @Published public internal(set) var isReconnecting = false
    /// The sender of the message being written; empty means the default.
    @Published public var draftFrom = "" {
        didSet { if oldValue != draftFrom { draftEdited() } }
    }
    /// The quoted mail an inline reply adds when it is sent.
    var inlineQuote = ""
    /// The signature the app put in the message being written, or adds when
    /// an inline reply is sent; empty when there is none.
    var draftSignature = ""
    /// The quoted or forwarded mail the message being written began with.
    var draftQuote = ""
    /// The people to suggest as recipients, best first.
    @Published public internal(set) var contacts: [Contact] = []
    @Published public internal(set) var showSenderPhotos: Bool
    /// What the account goes by on this device, and the colour it has.
    @Published public internal(set) var accountName: String?
    @Published public internal(set) var accountColor: MobileAccountColor
    /// Where the account's own picture is, when Google gave one.
    @Published public internal(set) var accountPicture: String?
    /// A photo behind an empty inbox.
    @Published public internal(set) var showInboxPhoto: Bool
    /// Just signed in, and no mail has come yet: it is on its way.
    @Published public internal(set) var isFirstLoad = false
    var firstLoadTask: Task<Void, Never>?
    @Published public internal(set) var labels: [MailLabel] = []
    /// When each snoozed thread in the list on screen comes back.
    @Published public internal(set) var snoozeTimes: [String: Date] = [:]
    /// Older mail for the list on screen is being fetched.
    @Published public internal(set) var isLoadingOlder = false
    /// Gmail has nothing further back for the list on screen.
    @Published public internal(set) var reachedOldest = false
    /// How many rows the list reads from the phone; grows as it is scrolled.
    var listLimit = MobileMailbox.inboxLimit
    /// Where the server's older pages begin and where the next one starts.
    var olderBefore: Date?
    var olderCursor: String?
    var olderStarted = false
    /// The list on screen: the inbox, another Gmail view, or one label.
    @Published public internal(set) var mailboxView: MobileMailboxView = .inbox
    /// Which of the listed threads are in the inbox right now.
    @Published public internal(set) var inboxThreadIDs: Set<String> = []
    @Published public var isMailboxMenuPresented = false
    /// The settings, as a page of the panel of mailboxes.
    @Published public var isSettingsPresented = false
    /// Under Later: the messages set to go out, not the mail coming back.
    @Published public var showsScheduled = false
    /// The main screen on show.
    @Published public var tab: MobileTab = .mail
    /// Rows are being selected in the list, which then has its own bar where
    /// the bar for moving between screens would be.
    @Published public var isSelectingThreads = false
    /// The list's switch: everything in the mailbox, or only what is unread.
    @Published public var unreadOnly = false
    @Published public internal(set) var activeThread: MailThread?
    @Published public internal(set) var activeThreadSource: MobileThreadSource = .cache
    /// Why a thread the reader asked for could not be loaded, by thread. A
    /// thread that is neither here nor open is still on its way.
    @Published public internal(set) var threadFailures: [String: String] = [:]
    @Published public internal(set) var isSyncing = false
    @Published public internal(set) var isDemo = false
    @Published public internal(set) var accountEmail: String?
    @Published public internal(set) var lastSyncAt: Date?
    @Published public var errorMessage: String?
    @Published public internal(set) var note: String?
    @Published public var query = "" {
        didSet {
            if oldValue != query {
                queryChanged(query)
                searchOtherAccounts()
            }
        }
    }
    /// What this account's own search found. The list on screen is
    /// `foundThreads`, which from the combined inbox is every account's.
    @Published public internal(set) var searchResults: [ThreadSummary] = [] {
        didSet { foundEverywhere = nil }
    }
    /// What every account found, put together; worked out when asked for.
    var foundEverywhere: CombinedInbox?
    @Published public internal(set) var isSearching = false
    /// The server is still looking through the whole mailbox.
    @Published public internal(set) var isSearchingServer = false
    @Published public internal(set) var queueItems: [MobileQueueItem] = []
    @Published public internal(set) var banner: RetractBannerState?
    /// The archive, trash or snooze just made, while it can be taken back.
    @Published public internal(set) var triageUndo: MobileTriageUndo?
    /// The messages being written and not sent, the one changed last first.
    /// They are on this phone only.
    @Published public internal(set) var drafts: [SavedDraft] = []
    /// The draft the composer left as it closed, while the line saying so,
    /// with its Delete, is on screen.
    @Published public internal(set) var savedDraftID: String?
    /// The drafts are on show where the list of mail would be.
    @Published public internal(set) var isDraftsPresented = false
    @Published public var path: [String] = [] {
        didSet {
            if let open = path.last, let other = elsewhere(open) {
                // A thread of another account, opened from the combined
                // inbox: that account comes on screen and opens it. Not
                // from inside this change, which the screens are watching.
                path = oldValue
                Task { @MainActor [weak self] in
                    self?.combined?.focus(other)
                    other.path = [open]
                }
                return
            }
            if let open = path.last {
                keyOrigin = open
            }
        }
    }
    /// The row the keyboard's row keys are on, while no thread is open.
    @Published var keyCursor: String?
    /// Something a key asked for that a screen has yet to carry out.
    @Published var keyRequest: MobileKeyRequest?
    /// The thread opened last: where the row keys start from.
    var keyOrigin: String?
    /// A thread being opened to be replied to: its screen begins the reply
    /// once the thread has loaded.
    var replyOnOpen: String?
    /// Going from shown to hidden is the composer closing, however it was
    /// closed, and the moment an unsent message is kept as a draft.
    @Published public var isComposerPresented = false {
        didSet { if oldValue, !isComposerPresented { composerClosed() } }
    }
    @Published public internal(set) var composerTitle = "Reply"
    @Published public var isSendLaterPresented = false
    /// A `mailto:` link that came before the account was ready.
    var pendingMailto: URL?
    @Published public var draftTo = "" {
        didSet { if oldValue != draftTo { draftEdited() } }
    }
    @Published public var draftCc = "" {
        didSet { if oldValue != draftCc { draftEdited() } }
    }
    @Published public var draftBcc = "" {
        didSet { if oldValue != draftBcc { draftEdited() } }
    }
    @Published public var draftSubject = "" {
        didSet { if oldValue != draftSubject { draftEdited() } }
    }
    @Published public var draftBody = "" {
        didSet { if oldValue != draftBody { draftEdited() } }
    }
    /// The same body as the editor wrote it, with its formatting, as HTML.
    /// Nil while the body is only the plain text the app itself put there.
    /// Whoever changes the body sets this first.
    @Published public var draftBodyHTML: String? {
        didSet { if oldValue != draftBodyHTML { draftEdited() } }
    }
    @Published public internal(set) var isSending = false
    /// The files and forwarded attachments of the message being written.
    @Published public internal(set) var draftAttachments: [ComposeAttachment] = [] {
        didSet { if oldValue != draftAttachments { draftEdited() } }
    }
    /// How far the uploads that go before a send have got; nil when none
    /// is running.
    @Published public internal(set) var uploadProgress: MobileUploadProgress?
    /// Picked photos or files are being copied into the app.
    @Published public internal(set) var isAttaching = false
    @Published public internal(set) var latencyLines: [LatencyReportLine] = []
    @Published public var endpointText: String
    @Published public internal(set) var deviceToken: String?
    @Published public internal(set) var pushStatus: String?
    @Published public internal(set) var notificationsEnabled: Bool
    @Published public internal(set) var newestMessageFirst: Bool

    // MARK: - Services

    let configuration: MobileConfiguration
    let recorder = LatencyRecorder()
    let store: LocalStore
    /// The calendar tab's own state. It asks the same server, for the same
    /// account, and is emptied when the account signs out.
    public let calendar: MobileCalendarModel
    var mailbox: MobileMailbox?

    var eventsTask: Task<Void, Never>?
    var bannerTask: Task<Void, Never>?
    var bannerWatchID: String?
    var bannerClearTask: Task<Void, Never>?
    var triageUndoTask: Task<Void, Never>?
    var searchTask: Task<Void, Never>?
    var sentRefreshTask: Task<Void, Never>?
    /// Thread loads in flight, so two askers share one.
    var threadLoads: [String: Task<Void, Never>] = [:]
    var noteTask: Task<Void, Never>?
    var replyInReplyToID: String?
    /// The message being written as the draft it is saved as: its id, what
    /// kind of message it is, and the thread and message it answers.
    var draftID = UUID().uuidString
    var draftKind: SavedDraft.Kind = .new
    var draftThreadID: String?
    var draftMessageID: String?
    /// The message as the composer was first given it, before a signature.
    var draftOpening = ComposeDraft(to: [])
    /// The message was sent or scheduled: closing the composer keeps nothing.
    var draftWasSent = false
    var draftSaveTask: Task<Void, Never>?
    var savedDraftTask: Task<Void, Never>?
    /// The last write of a draft to the phone. Each waits for the one
    /// before, so they land in the order they were made.
    var draftWrites: Task<Void, Never>?
    var didLoadDrafts = false
    /// Drafts changed here that the mail service has not been given yet.
    var draftsToSend: Set<String> = []
    /// The mail service's ids of drafts removed here and not there yet.
    var draftsToDelete: Set<String> = []
    /// The last piece of work with the mail service's drafts. Each waits
    /// for the one before, so a draft is never read while it is written.
    var remoteDraftWork: Task<Void, Never>?
    var remoteDraftTimer: Task<Void, Never>?
    /// The server's feed of changes being listened to, the read it has
    /// asked for, and whether it is heard: see `MobileAppModel+Feed.swift`.
    var feedTask: Task<Void, Never>?
    var feedRefresh: Task<Void, Never>?
    var feedIsLive = false
    var draftsReadAt: Date?
    /// What is typed under a thread and not saved yet.
    var pendingInlineReply: PendingInlineReply?
    var inlineSaveTask: Task<Void, Never>?
    /// The draft picked in the Drafts list, opened once that sheet is gone.
    var chosenDraftID: String?
    var chosenDraftTask: Task<Void, Never>?
    /// Kept files on their way between owners: being copied in for the
    /// composer, or coming back from a send that is being taken back.
    var heldFileIDs: Set<String> = []
    /// What a round of picking left out, gathered while the files come in.
    var filesTooLarge: [String] = []
    var filesUnreadable: [String] = []
    var openedThreads: [String: MailThread] = [:]
    /// Attachments the server knows by a newer id than the open thread does,
    /// keyed by the id on screen.
    var renumberedAttachments: [String: MailAttachment] = [:]
    private var didBootstrap = false
    /// The minute-by-minute look for due snoozes and scheduled sends.
    var dueTask: Task<Void, Never>?
    var didConfigurePush = false
    /// A notification tapped before the mailbox was ready.
    var pendingPush: MinusEmailPushPayload?

    /// Who does the mail work for the account: a server, or the demo.
    var backend: MobileBackend {
        MobileServices.makeBackend(configuration: configuration)
    }

    /// The account this model is for.
    public var accountKey: String {
        configuration.currentAccountKey
    }

    /// The server's own name for the account, which its notifications carry.
    public var serverAccountID: String? {
        configuration.accountId
    }

    /// Whether an address is already signed in as another account on this
    /// device. An account is here once: its mail, its notifications and
    /// its unread count would otherwise all be doubled.
    var isAccountTaken: ((String) -> Bool)?

    func alreadyHere(_ email: String?) -> Bool {
        guard let email, !email.isEmpty else { return false }
        return isAccountTaken?(email) ?? false
    }

    static func alreadyHereMessage(_ email: String?) -> String {
        "\(email ?? "That account") is already signed in on this device. Choose another account."
    }

    /// Set by whatever holds several accounts' models: it then owns what
    /// the app has one of (the number on the icon, the notification
    /// callbacks) and is told here when this account's part changes.
    var onUnreadChange: (() -> Void)?
    let isManaged: Bool
    var didSeedSample = false

    /// What this account adds to the number on the app's icon.
    public var badgeCount: Int {
        notificationsEnabled && !isDemo ? unreadCount : 0
    }

    public init(configuration: MobileConfiguration? = nil, managed: Bool = false) {
        let resolved = configuration ?? MobileConfiguration(secrets: KeychainSecretStore())
        self.isManaged = managed
        self.configuration = resolved
        let store = MobileServices.makeStore(accountKey: resolved.currentAccountKey)
        self.store = store
        self.calendar = MobileCalendarModel(store: store) {
            MobileServices.makeBackend(configuration: resolved).calendar
        }
        self.endpointText = resolved.endpointText
        self.isDemo = resolved.demoMode
        let sample = MobileSampleMailbox.account(for: resolved.currentAccountKey)
        self.accountEmail = resolved.demoMode ? sample.email : resolved.accountEmail
        self.deviceToken = resolved.pendingDeviceToken
        self.notificationsEnabled = resolved.notificationsEnabled
        self.newestMessageFirst = resolved.newestMessageFirst
        self.showSenderPhotos = resolved.showSenderPhotos
        self.accountName = resolved.demoMode ? sample.name : resolved.accountName
        self.accountColor = resolved.accountColor
        self.accountPicture = resolved.demoMode ? nil : resolved.accountPicture
        self.showInboxPhoto = resolved.showInboxPhoto
        self.ownSignatures = resolved.signatures
        self.ownSignatureHTML = resolved.signatureHTML
        self.calendarOnPhone = !resolved.demoMode && resolved.googleGrant != nil
        self.mailOnPhone = !resolved.demoMode && resolved.setup == .phone
        calendar.onFetched = { [weak self] events in
            self?.setCalendarReminders(for: events)
        }
    }

    /// Reminders of the events that are coming up, set on this device each
    /// time the calendar is read. None when notifications are off.
    private func setCalendarReminders(for events: [MobileCalendarEvent]) {
        let wanted = notificationsEnabled && !isDemo
        PushNotifications.setEventReminders(
            wanted ? MobileCalendarReminders.plan(events: events, now: Date()) : [],
            accountKey: accountKey
        )
    }

    /// Opens the panel of mailboxes on its page of settings.
    public func showSettings() {
        isSettingsPresented = true
        isMailboxMenuPresented = true
    }

    /// Shows the calendar, from a reminder of an event.
    public func showCalendar() {
        isMailboxMenuPresented = false
        tab = .calendar
    }

    // MARK: - Derived state

    public var visibleThreads: [ThreadSummary] {
        if isSearching {
            return foundThreads
        }
        let listed = listedThreads
        return unreadOnly ? listed.filter(\.unread) : listed
    }

    /// The list before the unread switch: this account's, or in the
    /// combined inbox every account's.
    private var listedThreads: [ThreadSummary] {
        if showsAllInboxes, let combined {
            return combined.inbox().threads
        }
        return threads
    }

    /// How much of the list on screen is unread, for the switch beside it.
    public var listUnreadLabel: String? {
        MobileFormatting.unreadCountLabel(listedThreads.filter(\.unread).count)
    }

    /// The user's labels as the mailbox menu lists them.
    public var labelRows: [MobileLabelRow] {
        MobileLabelTree.rows(from: labels)
    }

    /// A row's left swipe archives a thread that is in the inbox and brings
    /// back one that is not. Search results count as inbox mail, as before.
    public func isInInbox(_ threadID: String) -> Bool {
        if let other = elsewhere(threadID) {
            return other.isInInbox(threadID)
        }
        return isSearching || mailboxView == .inbox || inboxThreadIDs.contains(threadID)
    }

    /// The same for the open thread, which a notification can open without
    /// it being in the list on screen.
    public func openThreadIsInInbox(_ threadID: String) -> Bool {
        if isSearching || mailboxView == .inbox {
            return true
        }
        if threads.contains(where: { $0.id == threadID }) {
            return inboxThreadIDs.contains(threadID)
        }
        guard let opened = thread(for: threadID) else { return true }
        // Sample mail carries none of Gmail's own labels, so nothing says
        // it has left the inbox.
        let system = opened.labels.filter { $0.kind == .system }
        return system.isEmpty || system.contains(where: { $0.name == "INBOX" })
    }

    /// Whether the left swipe takes the row out of the list on screen.
    public var swipeRemovesRow: Bool {
        isSearching || mailboxView == .inbox || mailboxView == .trash
    }

    public var accountLabel: String {
        if isDemo {
            return accountEmail ?? MobileSampleMailbox.accountLabel
        }
        return accountEmail ?? "Signed in"
    }

    /// The account's name here when it has one, its address otherwise.
    public var accountTitle: String {
        if isDemo {
            return accountName ?? MobileSampleMailbox.accountLabel
        }
        return MobileAccountLook.title(name: accountName, email: accountEmail)
    }

    public var unreadBadge: String? {
        MobileFormatting.unreadCountLabel(unreadCount)
    }

    public var draftIsSendable: Bool {
        MobileReply.isSendable(currentDraft(), signature: draftSignature)
    }

    /// What the message being written still needs, or nil when it can go.
    public var draftMissing: MobileReply.Missing? {
        MobileReply.missing(from: currentDraft(), signature: draftSignature)
    }

    // MARK: - Bootstrap

    public func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true
        configurePush()

        if configuration.demoMode {
            startMailbox()
            phase = .ready
            Task { [weak self] in
                await self?.seedDemoIfNeeded()
                await self?.showCachedMail()
                await self?.refresh()
            }
            return
        }

        if configuration.isSignedIn {
            startMailbox()
            phase = .ready
            resumeNotifications()
            Task { [weak self] in
                // What the phone holds first, with no request in the way,
                // then new mail before anything else is asked for.
                await self?.showCachedMail()
                await self?.refresh()
                await self?.loadViewer()
                self?.deliverPendingPush()
            }
            return
        }

        phase = .signedOut
    }

    // MARK: - The combined inbox

    var combined: CombinedLink? {
        willSet { objectWillChange.send() }
    }

    // MARK: - Unsubscribe

    /// How the mailing a thread belongs to can be left, by thread, once
    /// its mail has been asked.
    @Published public internal(set) var unsubscribes: [String: MailUnsubscribe] = [:]
    /// The messages already asked about, so a thread is asked once.
    var unsubscribeAsked: Set<String> = []

    // MARK: - A notification's own buttons

    /// Told when notifications are turned on or off, which is one setting
    /// for every account on the device.
    var onNotificationsChange: ((Bool) -> Void)?

    // MARK: - Lifecycle

    public func scenePhaseChanged(_ phase: ScenePhaseLike) {
        switch phase {
        case .active:
            Task { [weak self] in
                await self?.mailbox?.resume()
                // New mail first: a notification may have come while the
                // app was away without iOS waking it to fetch. The refresh
                // also brings the queue and the send banner up to date.
                if let self, self.phase == .ready {
                    await self.refreshOnReturn()
                    // The reminders of events are only as new as the last
                    // time the calendar was read.
                    if !self.isDemo, self.notificationsEnabled {
                        await self.calendar.refresh(ifOlderThan: 15 * 60)
                    }
                }
                // A thread screen left empty while the app was away.
                if let self, let threadID = self.path.last, self.thread(for: threadID) == nil {
                    await self.open(threadID: threadID)
                }
            }
        case .background:
            saveDraftsNow()
            Task { [weak self] in
                await self?.mailbox?.suspend()
            }
        case .inactive:
            saveDraftsNow()
        }
    }
}

/// A tiny mirror of `ScenePhase` so the model does not import SwiftUI.
public enum ScenePhaseLike: Equatable {
    case active
    case inactive
    case background
}
