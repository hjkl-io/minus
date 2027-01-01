import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

struct InboxScreen: View {
    @EnvironmentObject var model: MobileAppModel
    @EnvironmentObject var accounts: MobileAccountsModel
    @Environment(\.minusEmailPalette) var palette

    @State var snoozeThreadID: String?
    /// Nil outside selection. Holding a row starts one.
    @State var selection: Set<String>?
    /// The threads the label sheet is open for; nil when it is closed.
    @State var labelTargets: [String]?
    /// Where each visible row is on screen, for selecting by dragging.
    @State var rowFrames = RowFrames()
    /// The drag that is selecting rows: where it began and what it does.
    @State var selectDrag: SelectDrag?
    /// The Mac's list of accounts is open under its badge.
    @State var accountMenuOpen = false
    /// The Mac's own search field has the keyboard.
    @FocusState var macSearchFocused: Bool
    /// The Mac's search field is out. It is put away while there is no
    /// search, and the list has the room.
    @State var macSearchOpen = false
    #if os(macOS)
    /// Two fingers moving sideways on the trackpad, told to the row under
    /// the pointer.
    @StateObject private var trackpad = TrackpadSwipes()
    #endif

    private var trackpadEvents: RowSwipeEvents? {
        #if os(macOS)
        return trackpad.events
        #else
        return nil
        #endif
    }

    /// The row a Shift-click on the Mac measures from.
    @State var selectAnchor: String?

    struct SelectDrag {
        let startY: CGFloat
        let before: Set<String>
        let adds: Bool
    }

    /// The trash has its own rules: nothing there is archived or snoozed,
    /// only moved back.
    var inTrash: Bool {
        model.mailboxView == .trash && !model.isSearching
    }

    /// The list is showing something that is not mail: the drafts, or the
    /// messages waiting to be sent.
    private var showsOtherRows: Bool {
        model.isDraftsPresented || model.showsQueue
    }

    /// The left swipe: out of the inbox for a thread that is in it, back in
    /// for one that is not.
    func leave(_ id: String, inInbox: Bool) {
        Task {
            if inInbox {
                await model.archive(threadID: id)
            } else {
                await model.moveToInbox(threadIDs: [id])
            }
        }
    }

    /// The open thread's row, and the row the keyboard is on, are marked:
    /// on the Mac the mark stays beside the open thread, and on a phone it
    /// is what the tap leaves behind as the thread slides in.
    private func isActive(_ id: String) -> Bool {
        if let open = model.path.last {
            return open == id
        }
        return model.keyCursor == id
    }

    /// Carries out what a key asked for, when it is this screen's to do.
    private func carryOut(_ request: MobileKeyRequest?) {
        guard let request else { return }
        switch request {
        case .snooze(let id):
            // An open thread asks for its own time.
            guard model.path.isEmpty else { return }
            if !inTrash {
                snoozeThreadID = id
            }
        case .label(let ids):
            if !inTrash, canLabel(ids) {
                labelTargets = ids
            }
        case .search:
            // The bar's button asks too: with the field out and being
            // typed in, it puts the field away again.
            if !Platform.isMac, macSearchShown, macSearchFocused {
                closeMacSearch()
            } else {
                openMacSearch()
            }
        case .select(let id):
            if selection == nil {
                selection = [id]
            } else {
                toggle(id)
            }
        case .selection(let action):
            switch action {
            case .archive:
                if inTrash {
                    restoreSelected()
                } else {
                    act(.archive)
                }
            case .toggleRead:
                act(.toggleRead)
            case .star:
                if !inTrash {
                    act(.toggleStar)
                }
            case .label:
                if !inTrash, let picked = selection, !picked.isEmpty, canLabel(Array(picked)) {
                    labelTargets = Array(picked)
                }
            default:
                selection = nil
            }
        case .endSearch:
            macSearchFocused = false
            macSearchOpen = false
        case .reply, .closeThread, .scrollThread:
            return
        }
        model.keyRequest = nil
    }

    var body: some View {
        // On the Mac a thread opens beside the list, not over it.
        NavigationStack(path: Platform.isMac ? Binding<[String]>.constant([]) : $model.path) {
            ScrollViewReader { scroller in
            MailList {
                if model.needsReconnect {
                    ReconnectNotice()
                        .padding(.horizontal, MinusEmailSpacing.lg)
                        .padding(.vertical, MinusEmailSpacing.sm)
                        .listRowSeparator(.hidden)
                        .listRowBackground(palette.background.color)
                        .listRowInsets(EdgeInsets())
                }
                if let note = model.note {
                    Text(note)
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textSecondary.color)
                        .listRowSeparator(.hidden)
                        .listRowBackground(palette.background.color)
                }

                if model.isDraftsPresented {
                    DraftRows()
                } else if model.showsQueue {
                    QueueRows()
                } else {
                ForEach(model.visibleThreads, id: \.id) { thread in
                    let inInbox = model.isInInbox(thread.id)
                    // A short swipe is enough: right snoozes, left archives
                    // (or, outside the inbox, moves the thread back to it).
                    // Holding a row starts a selection instead.
                    ShortSwipeRow(
                        selecting: selection != nil,
                        highlighted: isActive(thread.id),
                        swipes: trackpadEvents,
                        swipeID: thread.id,
                        leadingEnabled: !inTrash,
                        trailingIcon: inInbox ? "archivebox" : "tray.and.arrow.down",
                        trailingRemoves: model.swipeRemovesRow,
                        onLeading: { snoozeThreadID = thread.id },
                        onTrailing: { leave(thread.id, inInbox: inInbox) },
                        onTap: {
                            if modifierClick(thread.id) {
                                return
                            }
                            if selection != nil {
                                toggle(thread.id)
                            } else {
                                model.keyCursor = nil
                                model.path = [thread.id]
                            }
                        },
                        onHold: {
                            if selection == nil {
                                Haptics.firm()
                                selection = [thread.id]
                            }
                        },
                        onSelectDrag: { y, adding in dragSelect(to: y, adding: adding) },
                        onSelectDragEnd: { selectDrag = nil }
                    ) {
                        // The text keeps to the margin the search field and
                        // the bar's buttons keep; the unread dot sits outside
                        // it.
                        // In the combined inbox a row is drawn as its own
                        // account draws it, and says whose it is.
                        ThreadRow(
                            thread: thread,
                            selected: selection.map { $0.contains(thread.id) },
                            account: model.accountTag(of: thread.id)
                        )
                        .environmentObject(model.owner(of: thread.id))
                        .padding(.horizontal, Platform.listMargin)
                        .overlay(alignment: .trailing) {
                            AccountEdge(color: model.accountColor(of: thread.id))
                        }
                    }
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { rowFrames.frames[thread.id] = proxy.frame(in: .global) }
                                .onChange(of: proxy.frame(in: .global)) { _, frame in
                                    rowFrames.frames[thread.id] = frame
                                }
                                .onDisappear { rowFrames.frames[thread.id] = nil }
                        }
                    )
                    .listRowSeparator(.hidden)
                    .listRowBackground(palette.background.color)
                    .listRowInsets(EdgeInsets())
                    .macContextMenu {
                        rowMenu(for: thread, inInbox: inInbox)
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(named: "Snooze") {
                        if !inTrash {
                            snoozeThreadID = thread.id
                        }
                    }
                    .accessibilityAction(named: Text(inInbox ? "Archive" : "Move to Inbox")) {
                        leave(thread.id, inInbox: inInbox)
                    }
                    .accessibilityAction(named: "Select") {
                        if selection == nil {
                            selection = [thread.id]
                        } else {
                            toggle(thread.id)
                        }
                    }
                }

                // Further back: first what the phone holds, then Gmail.
                if model.canLoadOlder, selection == nil {
                    Group {
                        if model.isLoadingOlder {
                            ProgressView()
                                .tint(palette.accent.color)
                        } else {
                            Button("Load older mail") {
                                Task { await model.loadOlderList() }
                            }
                            .buttonStyle(.plain)
                            .minusEmailType(MinusEmailTypography.footnote)
                            .foregroundColor(palette.accent.color)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, MinusEmailSpacing.lg)
                    .listRowSeparator(.hidden)
                    .listRowBackground(palette.background.color)
                    // Reaching the end of the list asks by itself.
                    .onAppear {
                        Task { await model.loadOlderList(quietly: true) }
                    }
                } else if model.reachedOldest, !model.isSearching, !model.visibleThreads.isEmpty {
                    Text("That is all of it.")
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textTertiary.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, MinusEmailSpacing.lg)
                        .listRowSeparator(.hidden)
                        .listRowBackground(palette.background.color)
                }
                }
            }
            // A row that leaves closes up instead of vanishing, and quickly:
            // the swipe has already said what happens.
            .animation(.easeOut(duration: MinusEmailMotion.quick), value: model.visibleThreads.map(\.id))
            .minusEmailListBackground(palette)
            .lightTopEdge(palette)
            // The row the keys moved to is brought into view.
            .onChange(of: model.keyCursor) { _, id in
                if let id {
                    withAnimation(.easeOut(duration: MinusEmailMotion.quick)) {
                        scroller.scrollTo(id)
                    }
                }
            }
            .onChange(of: model.keyRequest) { _, request in
                carryOut(request)
            }
            #if os(macOS)
            .onAppear {
                trackpad.rowAt = { [rowFrames] point in rowFrames.id(at: point) }
                // Only while the list is what the pointer is over: the rows
                // stay where they were under another screen.
                trackpad.enabled = { [weak model] in
                    guard let model else { return false }
                    return model.tab == .mail && !model.isMailboxMenuPresented && !model.isSelectingThreads
                }
                trackpad.install()
            }
            #endif
            .pullToRefresh {
                await model.refreshList()
            }
            // Not drawn: the switch sits where the title would. It still names
            // the screen for VoiceOver and for the reader's back button.
            .navigationTitle(model.listTitle)
            .navigationDestination(for: String.self) { threadID in
                // Its own identity per thread: a notification can swap the
                // thread on screen, and the reader must start afresh then.
                ThreadScreen(threadID: threadID)
                    .id(threadID)
            }
            .overlay {
                if model.isDraftsPresented {
                    if model.drafts.isEmpty {
                        EmptyListNote(
                            headline: "No drafts.",
                            message: "A message you close without sending waits here until you send or delete it."
                        )
                    }
                } else if model.showsQueue {
                    if model.queueItems.isEmpty {
                        EmptyListNote(
                            headline: "Nothing scheduled.",
                            message: "A message set to send later waits here until its time. You can cancel it until then."
                        )
                    }
                } else if model.visibleThreads.isEmpty {
                    if model.isFirstLoad, model.mailboxView == .inbox, !model.isSearching {
                        FirstLoadView()
                    } else if model.isSyncing || model.isSearchingServer {
                        ProgressView()
                            .tint(palette.accent.color)
                    } else {
                        EmptyInboxView(
                            isDemo: model.isDemo,
                            isSearching: model.isSearching,
                            isInbox: model.mailboxView == .inbox,
                            isUnreadOnly: model.unreadOnly,
                            showsPhoto: model.showInboxPhoto,
                            isSnoozed: model.mailboxView == .snoozed
                        ) {
                            Task { await model.refreshList() }
                        }
                    }
                }
            }
            .snoozeChooser(threadID: $snoozeThreadID)
            .sheet(isPresented: Binding(
                get: { labelTargets != nil },
                set: { if !$0 { labelTargets = nil } }
            ), onDismiss: { selection = nil }) {
                // The labels offered are those of the threads' account.
                LabelPicker(threadIDs: labelTargets ?? [])
                    .environmentObject(labelTargets?.first.map { model.owner(of: $0) } ?? model)
                    .macSheetSize(width: MinusEmailSheetWidth.narrow, height: MinusEmailSheetHeight.regular)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let picked = selection {
                    HStack(spacing: 0) {
                        if inTrash {
                            BarButton(systemImage: "tray.and.arrow.down", label: "Move selected to the inbox", title: "Move to Inbox") {
                                restoreSelected()
                            }
                        } else if model.mailboxView == .spam, !model.isSearching {
                            BarButton(systemImage: "tray.and.arrow.down", label: "Selected are not spam", title: "Not Spam") {
                                let ids = Array(selection ?? [])
                                selection = nil
                                Task { await model.setSpam(false, threadIDs: ids) }
                            }
                        } else {
                            BarButton(systemImage: "archivebox", label: "Archive selected", title: "Archive") {
                                act(.archive)
                            }
                        }
                        BarButton(systemImage: "envelope.badge", label: "Mark selected read or unread", title: "Read / Unread") {
                            act(.toggleRead)
                        }
                        if !inTrash {
                            BarButton(systemImage: "star", label: "Star or unstar selected", title: "Star") {
                                act(.toggleStar)
                            }
                            BarButton(systemImage: "tag", label: "Label selected", title: "Label") {
                                if canLabel(Array(picked)) {
                                    labelTargets = Array(picked)
                                }
                            }
                            BarButton(systemImage: "trash", label: "Move selected to trash", title: "Trash") {
                                act(.trash)
                            }
                        }
                    }
                    .floatingBar(palette)
                    .disabled(picked.isEmpty)
                    .opacity(picked.isEmpty ? MinusEmailOpacity.disabled : 1)
                    .padding(.horizontal, MinusEmailSpacing.lg)
                    .padding(.vertical, MinusEmailSpacing.sm)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .listBar()
            .safeAreaInset(edge: .top, spacing: 0) { topInset }
            .modifier(AccountMenuOverlay(isOpen: $accountMenuOpen))
            // The bar for moving between screens gives way to this list's
            // own bar while rows are being selected.
            .onChange(of: selection != nil, initial: true) { _, selecting in
                model.isSelectingThreads = selecting
            }
            .onChange(of: model.isSearching) { _, _ in selection = nil }
            .onChange(of: model.mailboxView) { _, _ in selection = nil }
            .onChange(of: showsOtherRows) { _, _ in selection = nil }
            .onChange(of: model.showsScheduled) { _, shown in
                if shown {
                    Task { await model.refreshQueue() }
                }
            }
            .toolbar {
                // Mailboxes and labels. A tap only: both sideways swipes on
                // a row are taken, so the menu has no edge swipe.
                if selection == nil {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            model.isMailboxMenuPresented = true
                        } label: {
                            Image(systemName: "line.3.horizontal").barSymbol(palette)
                        }
                        .accessibilityLabel("Mailboxes")
                    }
                }
                // One line: the mailbox and its unread count on one side of
                // the switch, only the unread mail on the other.
                ToolbarItem(placement: .principal) {
                    if let picked = selection {
                        Text(picked.isEmpty ? "Select" : "\(picked.count) selected")
                            .minusEmailType(MinusEmailTypography.headline)
                            .foregroundColor(palette.textPrimary.color)
                    } else {
                        unreadSwitch
                    }
                }
                // Whose mail this is, once there is more than one account.
                if selection == nil, accounts.accounts.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        AccountSwitcher()
                    }
                }
                if selection != nil {
                    // Both on the right: take everything, or leave. The new
                    // message button is not here at all while selecting; an
                    // invisible one stretched the group it shared.
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Select all") {
                            selection = Set(model.visibleThreads.map(\.id))
                        }
                        Button {
                            selection = nil
                        } label: {
                            Image(systemName: "xmark").barSymbol(palette)
                        }
                        .accessibilityLabel("Stop selecting")
                    }
                }
            }
            }
        }
    }
}
