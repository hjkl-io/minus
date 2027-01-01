import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

/// The accounts signed in on this device. Each has its own app model, with
/// its own mail, sign-in and store, and all of them are at work at once:
/// mail arrives for an account that is not on screen. One of them is on
/// screen at a time.
///
/// Nothing here assumes that only one account can be shown: a list over
/// several accounts would read from the same models, which is what a
/// combined inbox will need.
@MainActor
public final class MobileAccountsModel: ObservableObject {
    /// One account as a list of accounts shows it.
    public struct Account: Identifiable, Equatable {
        public let id: String
        /// The account's address.
        public let label: String
        /// Its name on this device, or its address when it has none.
        public let title: String
        public let color: MobileAccountColor
        /// Its picture: Google's, or failing that Gravatar's for the address.
        public let photo: URL?
        public let unread: Int
        public let onDevice: Bool
        /// Where its mail is kept: this device, Minus Sync, or a server.
        public let home: MobileMailHome
        public let needsReconnect: Bool
    }

    /// The one the app's delegate and its notifications reach, whether or
    /// not a window has been shown yet.
    public static let shared = MobileAccountsModel()

    /// The account on screen.
    @Published public private(set) var current: MobileAppModel
    @Published public private(set) var currentKey: String
    @Published public private(set) var accounts: [Account] = []
    /// The account being signed in to, while its sign-in screen is shown.
    @Published public private(set) var addingKey: String?
    /// Every account's inbox is shown as one list. The account "on
    /// screen" is then the one last worked in: its thread is the open one,
    /// and its other lists, calendar and settings are the ones shown.
    @Published public private(set) var showsAllInboxes = false
    /// The combined inbox was asked for. It shows once two accounts are in.
    private var wantsAllInboxes: Bool {
        get { UserDefaults.standard.bool(forKey: allInboxesKey) }
        set { UserDefaults.standard.set(newValue, forKey: allInboxesKey) }
    }
    private var allInboxesKey: String {
        isSample ? "minus.ios.sample.allInboxes" : "minus.ios.allInboxes"
    }
    /// These are the sample's invented accounts, not the ones signed in.
    /// They keep away from what belongs to the real ones: notifications
    /// and the number on the app's icon.
    public let isSample: Bool
    private var combinedInbox = CombinedInbox.empty
    private lazy var combinedLink = MobileAppModel.CombinedLink(
        inbox: { [weak self] in self?.combinedInbox ?? .empty },
        model: { [weak self] key in self?.sessions[key] },
        everyone: { [weak self] in self.map { Array($0.sessions.values) } ?? [] },
        focus: { [weak self] model in self?.focus(model) }
    )

    private let configuration: MobileConfiguration
    private(set) var sessions: [String: MobileAppModel] = [:]
    let widgets = WidgetFeed()
    private let watch = ForegroundWatch()
    private var watches: [String: Set<AnyCancellable>] = [:]
    /// The accounts that have been signed in since the app started.
    private var ready: Set<String> = []
    /// Where a sign-in that is given up goes back to.
    private var returnKey: String?
    private var didStart = false

    /// The sample: two invented accounts, laid out afresh, with their own
    /// preferences and stores. The accounts signed in are not touched and
    /// go on working behind it.
    public static func sample() -> MobileAccountsModel {
        let suite = "email.minus.sample"
        // Never the app's own preferences: the sample must not reach them.
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let configuration = MobileConfiguration(defaults: defaults, secrets: InMemorySecretStore())
        configuration.demoMode = true
        for key in MobileSampleMailbox.accountKeys {
            configuration.addAccount(key: key)
            let account = MobileSampleMailbox.account(for: key)
            let own = configuration.tied(to: key)
            own.accountName = account.name
            own.accountColor = account.color
        }
        // The place every install starts with is not one of the sample's.
        configuration.removeAccount(MobileConfiguration.primaryAccount)
        // It opens on every inbox as one list.
        UserDefaults.standard.set(true, forKey: "minus.ios.sample.allInboxes")
        return MobileAccountsModel(configuration: configuration, sample: true)
    }

    public init(configuration: MobileConfiguration? = nil, sample: Bool = false) {
        self.isSample = sample
        let resolved = configuration ?? MobileConfiguration(secrets: KeychainSecretStore())
        self.configuration = resolved
        // A sign-in begun and never finished leaves a place with nobody in
        // it. With another account here, such a place is not kept.
        if resolved.accountKeys.count > 1, !resolved.demoMode {
            for key in resolved.accountKeys where !resolved.tied(to: key).isSignedIn {
                resolved.removeAccount(key)
            }
        }
        let key = resolved.lastShownAccountKey
        let model = MobileAppModel(configuration: resolved.tied(to: key), managed: true)
        self.current = model
        self.currentKey = key
        sessions[key] = model
    }

    /// Starts every account. Safe to call more than once.
    public func start() {
        guard !didStart else { return }
        didStart = true
        if !isSample {
            configurePush()
        }
        for key in configuration.accountKeys {
            let model = session(for: key)
            watch(model, key: key)
            model.bootstrap()
        }
        rebuild()
    }

    public var canAddAccount: Bool {
        addingKey == nil && !current.isDemo && current.phase == .ready
    }

    /// The server the account before this sign-in uses, offered as the one
    /// to sign in through.
    public var suggestedServer: String? {
        returnKey.flatMap { sessions[$0]?.serverAddress }
    }

    /// True while there is another account to go back to from a sign-in.
    public var canCancelAdding: Bool {
        addingKey != nil
    }

    // MARK: - Writing from another account

    /// An address of another account that a new message can go out from.
    public struct Sender: Identifiable, Equatable {
        public let accountKey: String
        public let accountTitle: String
        public let email: String
        public let name: String?

        public var id: String { "\(accountKey)|\(email)" }
    }

    /// The other accounts' addresses, account by account in the order the
    /// accounts are listed.
    public var otherSenders: [Sender] {
        accounts.filter { $0.id != currentKey }.flatMap { account -> [Sender] in
            guard let model = sessions[account.id], !model.isDemo else { return [] }
            if model.senderAddresses.isEmpty {
                return (model.accountEmail).map {
                    [Sender(accountKey: account.id, accountTitle: account.title, email: $0, name: nil)]
                } ?? []
            }
            return model.senderAddresses.map {
                Sender(accountKey: account.id, accountTitle: account.title, email: $0.email, name: $0.name)
            }
        }
    }

    /// Moves the message being written to another account, which comes on
    /// screen with it in its composer, to send from this address.
    public func write(from sender: Sender) {
        guard let target = sessions[sender.accountKey], target !== current, target.phase == .ready,
              let handed = current.handOverDraft()
        else { return }
        if showsAllInboxes {
            focus(target)
        } else {
            show(sender.accountKey)
        }
        Task { @MainActor in
            // Once the composer it came from has gone.
            try? await Task.sleep(nanoseconds: 500_000_000)
            target.takeDraft(handed, from: sender.email)
        }
    }

    // MARK: - Moving between accounts

    /// The identity of what is on screen: the screens are built afresh when
    /// it changes. In the combined inbox it stays the same from account to
    /// account, so the list keeps its place while the account under it
    /// changes.
    public var screenID: String {
        showsAllInboxes ? "all-inboxes" : currentKey
    }

    public var canShowAllInboxes: Bool {
        accounts.count > 1 && addingKey == nil
    }

    /// Shows every account's inbox as one list.
    public func showAllInboxes() {
        guard canShowAllInboxes else { return }
        wantsAllInboxes = true
        current.isMailboxMenuPresented = false
        combine()
        for model in sessions.values where model.phase == .ready && model.mailboxView != .inbox {
            Task { await model.show(.inbox) }
        }
    }

    /// Turns the combined inbox on or off to match what was asked for and
    /// how many accounts there are, and ties the accounts together or lets
    /// them go.
    private func combine() {
        let on = wantsAllInboxes && accounts.count > 1
        if on {
            recombine()
        }
        for model in sessions.values {
            let tied = on && model.phase == .ready
            if tied != (model.combined != nil) {
                model.combined = tied ? combinedLink : nil
                // A search made from the combined inbox was every
                // account's; it does not stay behind in the others.
                if !tied, model !== current, !model.query.isEmpty {
                    model.query = ""
                }
            }
        }
        if showsAllInboxes != on {
            showsAllInboxes = on
        }
    }

    /// Puts the inboxes together again: one of them changed.
    private func recombine() {
        let inboxes = accounts.compactMap { account -> (account: String, threads: [ThreadSummary])? in
            guard let model = sessions[account.id], model.mailboxView == .inbox else {
                return nil
            }
            return (account.id, model.threads)
        }
        let next = CombinedInbox(inboxes)
        guard next != combinedInbox else { return }
        // The account on screen draws the list; it is told to draw again.
        current.objectWillChange.send()
        combinedInbox = next
    }

    /// In the combined inbox: another account takes the screen, with the
    /// place the keys are at and what the list is showing carried over.
    private func focus(_ model: MobileAppModel) {
        guard showsAllInboxes, model !== current,
              let key = sessions.first(where: { $0.value === model })?.key
        else { return }
        let previous = current
        model.keyCursor = previous.keyCursor
        model.keyOrigin = previous.keyOrigin
        model.unreadOnly = previous.unreadOnly
        model.isSelectingThreads = previous.isSelectingThreads
        model.tab = previous.tab
        if !previous.path.isEmpty {
            previous.path = []
        }
        // Its inbox stays part of the list when it is no longer in front.
        if previous.mailboxView != .inbox, previous.phase == .ready {
            Task { await previous.show(.inbox) }
        }
        current = model
        currentKey = key
        configuration.show(accountKey: key)
    }

    public func show(_ key: String) {
        // Choosing an account is leaving the combined inbox for it.
        if wantsAllInboxes {
            wantsAllInboxes = false
            combine()
        }
        guard key != currentKey, let model = sessions[key] else { return }
        if let adding = addingKey, adding != key {
            // Leaving a sign-in for another account gives the sign-in up.
            discardAdding()
        }
        current = model
        currentKey = key
        configuration.show(accountKey: key)
    }

    /// The next stop in the round a tap on the list's badge makes: every
    /// inbox as one list, then each account in turn, then all of them again.
    public func showNextInRound() {
        let keys = accounts.map(\.id)
        guard keys.count > 1, addingKey == nil else { return }
        if showsAllInboxes {
            show(keys[0])
        } else if let index = keys.firstIndex(of: currentKey), index + 1 < keys.count {
            show(keys[index + 1])
        } else {
            showAllInboxes()
        }
    }

    /// An account's own model, for a page about that account whichever one
    /// is on screen.
    public func model(for key: String) -> MobileAppModel? {
        sessions[key]
    }

    /// Makes a change in every account: what is set for the whole app is
    /// kept once, and each account shows its own copy of it.
    public func everyAccount(_ change: (MobileAppModel) -> Void) {
        for model in sessions.values {
            change(model)
        }
    }

    /// Signs every account out. One that cannot leave yet, because it has
    /// mail still to send, stays and says so.
    public func signOutAll() async {
        let front = currentKey
        for key in accounts.map(\.id) where key != front {
            await sessions[key]?.signOut()
        }
        await sessions[front]?.signOut()
    }

    /// The account after the one on screen, for a key.
    public func showNext() {
        let keys = accounts.map(\.id)
        guard keys.count > 1, let index = keys.firstIndex(of: currentKey) else { return }
        show(keys[(index + 1) % keys.count])
    }

    /// Makes room for another account and shows its sign-in.
    public func beginAdding() {
        guard canAddAccount else { return }
        let key = configuration.addAccount()
        let model = session(for: key)
        watch(model, key: key)
        returnKey = currentKey
        addingKey = key
        current = model
        currentKey = key
        model.bootstrap()
    }

    /// Gives up the sign-in and goes back to the account that was on screen.
    public func cancelAdding() {
        guard addingKey != nil else { return }
        let back = returnKey
        discardAdding()
        if let back, let model = sessions[back] {
            current = model
            currentKey = back
        }
    }

    private func discardAdding() {
        guard let key = addingKey else { return }
        addingKey = nil
        returnKey = nil
        forget(key)
    }

    private func forget(_ key: String) {
        sessions[key] = nil
        watches[key] = nil
        ready.remove(key)
        configuration.removeAccount(key)
    }

    private func session(for key: String) -> MobileAppModel {
        if let model = sessions[key] {
            return model
        }
        let model = MobileAppModel(configuration: configuration.tied(to: key), managed: true)
        sessions[key] = model
        return model
    }

    // MARK: - Following each account

    private func watch(_ model: MobileAppModel, key: String) {
        guard watches[key] == nil else { return }
        var bag = Set<AnyCancellable>()
        model.$phase
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                MainActor.assumeIsolated { self?.phaseChanged(key, to: phase) }
            }
            .store(in: &bag)
        // The combined inbox follows every account's own.
        model.$threads
            .map { _ in () }
            .merge(with: model.$mailboxView.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.showsAllInboxes else { return }
                    self.recombine()
                }
            }
            .store(in: &bag)
        // A search made from the combined inbox lists what each found.
        model.$searchResults
            .map { _ in () }
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak model] _ in
                MainActor.assumeIsolated {
                    guard let self, self.showsAllInboxes, let model, model !== self.current else { return }
                    self.current.otherAccountFound()
                }
            }
            .store(in: &bag)
        // What the list of accounts shows of each.
        Publishers.CombineLatest3(model.$unreadCount, model.$accountEmail, model.$needsReconnect)
            .map { "\($0)|\($1 ?? "")|\($2)" }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            }
            .store(in: &bag)
        Publishers.CombineLatest4(
            model.$accountName, model.$accountColor, model.$accountPicture, model.$showSenderPhotos
        )
            .map { "\($0 ?? "")|\($1.rawValue)|\($2 ?? "")|\($3)" }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            }
            .store(in: &bag)
        model.onUnreadChange = { [weak self] in
            self?.showBadge()
        }
        model.isAccountTaken = { [weak self, weak model] email in
            guard let self else { return false }
            return self.sessions.values.contains { other in
                other !== model && other.phase == .ready && !other.isDemo
                    && other.accountEmail?.caseInsensitiveCompare(email) == .orderedSame
            }
        }
        model.onNotificationsChange = { [weak self, weak model] enabled in
            guard let self else { return }
            for other in self.sessions.values where other !== model {
                Task { await other.adoptNotifications(enabled: enabled) }
            }
        }
        watches[key] = bag
    }

    private func phaseChanged(_ key: String, to phase: MobileAppModel.Phase) {
        switch phase {
        case .ready:
            ready.insert(key)
            if addingKey == key {
                // The sign-in went through: the account stays.
                addingKey = nil
                returnKey = nil
                configuration.show(accountKey: key)
            }
        case .signedOut:
            // An account that signs out leaves, when another is here to
            // show. The only account stays, as a sign-in screen.
            if ready.contains(key), sessions.count > 1 {
                forget(key)
                if currentKey == key, let next = configuration.accountKeys.first(where: { sessions[$0] != nil }),
                   let model = sessions[next] {
                    current = model
                    currentKey = next
                    configuration.show(accountKey: next)
                }
            }
        case .launching:
            break
        }
        rebuild()
    }

    private func rebuild() {
        let listed = configuration.accountKeys.compactMap { key -> Account? in
            guard key != addingKey, let model = sessions[key], model.phase == .ready else { return nil }
            return Account(
                id: key,
                label: model.accountLabel,
                title: model.accountTitle,
                color: model.accountColor,
                photo: Self.photo(of: model),
                unread: model.unreadCount,
                onDevice: model.mailOnPhone,
                home: model.mailHome,
                needsReconnect: model.needsReconnect
            )
        }
        if listed != accounts {
            accounts = listed
        }
        combine()
        showBadge()
    }

    private static func photo(of model: MobileAppModel) -> URL? {
        guard !model.isDemo else { return nil }
        if let picture = model.accountPicture.flatMap(URL.init(string:)) {
            return picture
        }
        guard model.showSenderPhotos, let email = model.accountEmail else { return nil }
        return MobileFormatting.gravatarURL(for: email, size: 144)
    }

    /// The number on the app's icon: unread mail across the accounts.
    private func showBadge() {
        guard !isSample else { return }
        PushNotifications.setBadge(sessions.values.reduce(0) { $0 + $1.badgeCount })
    }

    // MARK: - The app's life, told to every account

    public func scenePhaseChanged(_ phase: ScenePhaseLike) {
        for model in sessions.values {
            model.scenePhaseChanged(phase)
        }
        switch phase {
        case .active:
            sessions.values.forEach { $0.startFeed() }
            watch.start { [weak self] in await self?.askForChanges() }
            tellWidgets()
        case .background:
            sessions.values.forEach { $0.stopFeed() }
            watch.stop()
            tellWidgets()
        case .inactive:
            break
        }
    }

    private func askForChanges() async {
        guard !isSample else { return }
        // The list only: a notification of new mail is the push's to give.
        // An account whose server is heard telling of changes is left be.
        for model in Array(sessions.values) where model.phase == .ready && !model.isDemo && !model.feedKeepsUp {
            await model.refresh()
        }
        tellWidgets()
    }

    // MARK: - Notifications

    private func configurePush() {
        let center = PushCenter.shared
        center.onToken = { [weak self] hex in
            Task { @MainActor in
                guard let self else { return }
                for model in self.sessions.values {
                    model.handleDeviceToken(hex)
                }
            }
        }
        center.onNotification = { [weak self] payload, target, opened in
            Task { @MainActor in
                guard let self else { return }
                let key = self.key(for: target)
                // Only a tap may change what is on screen.
                if opened, key != self.currentKey {
                    // In the combined inbox the account comes forward and
                    // the list stays as it is.
                    if self.showsAllInboxes, let model = self.sessions[key] {
                        self.focus(model)
                    } else {
                        self.show(key)
                    }
                }
                self.sessions[key]?.handlePush(payload)
            }
        }
        center.onFailure = { [weak self] message in
            Task { @MainActor in self?.current.showPushFailure(message) }
        }
        center.onBackground = { [weak self] done in
            Task { @MainActor in
                guard let self else {
                    done()
                    return
                }
                for model in self.sessions.values where model.phase == .ready {
                    await model.refreshAnnouncingNewMail()
                }
                await self.tellWidgets(before: done)
            }
        }
        center.onAction = { [weak self] action, threadID, target, done in
            Task { @MainActor in
                guard let self else {
                    done()
                    return
                }
                // The app may have been started for this alone.
                self.start()
                if let model = self.sessions[self.key(for: target)] {
                    switch action {
                    case .archive:
                        await model.archiveFromNotification(threadID: threadID)
                    case .reply(let text):
                        await model.replyFromNotification(threadID: threadID, text: text)
                    }
                }
                done()
            }
        }
    }

    /// The account a notification is for: the one it names, or the one on
    /// screen when it names none that is here.
    private func key(for target: PushTarget) -> String {
        if let key = target.accountKey, sessions[key] != nil {
            return key
        }
        if let id = target.serverAccountID,
           let match = sessions.first(where: { $0.value.serverAccountID == id })?.key {
            return match
        }
        return currentKey
    }
}
