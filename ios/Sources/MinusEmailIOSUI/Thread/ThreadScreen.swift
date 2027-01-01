import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import QuickLook
import SwiftUI

/// How the reply pill answers the thread.
enum ReplyMode: String, CaseIterable {
    case reply = "Reply"
    case replyAll = "Reply all"
    case forward = "Forward"

    var systemImage: String {
        switch self {
        case .reply: return "arrowshape.turn.up.left"
        case .replyAll: return "arrowshape.turn.up.left.2"
        case .forward: return "arrowshape.turn.up.right"
        }
    }
}

struct ThreadScreen: View {
    @EnvironmentObject var model: MobileAppModel
    @Environment(\.minusEmailPalette) var palette
    let threadID: String

    @State private var snoozeThreadID: String?
    /// The scroll view the thread is in, for the keys that read on.
    @StateObject private var scroll = ScrollHandle()
    @State private var asksUnsubscribe = false
    @Environment(\.openURL) private var openURL
    /// Messages whose open/closed state the reader flipped by hand.
    @State private var toggled: Set<String> = []
    /// A long thread starts folded: its first messages, then what is new.
    @State private var showsWholeThread = false
    /// Where the end of the folded thread begins, fixed when the thread is
    /// first shown so that reading it, or a new reply, never folds more away.
    @State var tailStartID: String?
    /// The thread was scrolled to where reading resumes, once.
    @State private var didFocus = false
    /// Nil until the reader picks one; then the pill keeps that choice.
    @State var chosenMode: ReplyMode?
    /// The reply being written under the thread.
    @State var isReplyingInline = false
    @State var inlineText = ""
    /// The same reply with its formatting, as HTML.
    @State var inlineHTML: String?
    /// The box has had its text, saved or typed: a saved reply goes into it
    /// once, when the thread is opened, and never over what is being typed.
    @State private var inlineTextIsSettled = false
    @State var inlineFocused = false

    var thread: MailThread? {
        model.thread(for: threadID)
    }

    var account: MailIdentity {
        model.identity
    }

    var body: some View {
        ScrollView {
            ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                if let thread {
                    subjectLine(thread.subject)

                    let tailStart = tailStartID ?? MobileThreadOutline.tailStart(of: thread.messages)
                    let tailIndex = thread.messages.firstIndex { $0.id == tailStart }
                    let rows = MobileThreadOutline.rows(
                        count: thread.messages.count,
                        tailStart: tailIndex,
                        expanded: showsWholeThread,
                        newestFirst: model.newestMessageFirst
                    )
                    ForEach(rows, id: \.self) { row in
                        switch row {
                        case .message(let index):
                            let message = thread.messages[index]
                            // The last message, and everything unread, is open.
                            let opens = MobileThreadOutline.opensByDefault(
                                index,
                                count: thread.messages.count,
                                tailStart: tailIndex
                            )
                            let isOpen = opens != toggled.contains(message.id)
                            ThreadMessageView(
                                message: message,
                                account: account,
                                isOpen: isOpen
                            ) {
                                toggle(message.id)
                            }
                            .id(message.id)
                        case .hidden(let count):
                            Button {
                                showsWholeThread = true
                            } label: {
                                Text("Show \(count) more messages")
                                    .minusEmailType(MinusEmailTypography.footnote)
                                    .foregroundColor(palette.accent.color)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, MinusEmailSpacing.md)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows the whole conversation")
                        }
                        Divider()
                    }
                } else if let reason = model.threadFailures[threadID] {
                    VStack(alignment: .leading, spacing: MinusEmailSpacing.md) {
                        Text("This thread could not be loaded.")
                            .minusEmailType(MinusEmailTypography.body)
                            .foregroundColor(palette.textSecondary.color)
                        Text(reason)
                            .minusEmailType(MinusEmailTypography.footnote)
                            .foregroundColor(palette.textTertiary.color)
                        Button("Try again") {
                            Task { await model.open(threadID: threadID) }
                        }
                        .buttonStyle(.bordered)
                        .tint(palette.accent.color)
                    }
                } else {
                    // Still on its way: only a load that has given up says so.
                    ProgressView()
                        .tint(palette.accent.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, MinusEmailSpacing.colossal)
                        .accessibilityLabel("Loading the thread")
                }
            }
            .padding(.horizontal, Platform.isMac ? MacBar.margin : MinusEmailSpacing.xl)
            .padding(.vertical, MinusEmailSpacing.lg)
            // The Mac's reading pane keeps lines a readable length. A
            // touch screen gives the thread all its width, as the list has.
            .frame(maxWidth: Platform.isMac ? MinusEmailLayout.readingMaxWidth : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            // Opens where reading resumes: at the first unread message, or
            // the last one when all of it has been read.
            .onChange(of: tailStartID, initial: true) { _, start in
                guard let start, !didFocus, !model.newestMessageFirst,
                      let thread, thread.messages.first?.id != start
                else { return }
                didFocus = true
                Task { @MainActor in
                    // After the rows are laid out.
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    proxy.scrollTo(start, anchor: .top)
                }
            }
            }
        }
        .minusEmailScreenBackground(palette)
        .lightTopEdge(palette)
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .principal) {
                if let thread, let person = MobileFormatting.counterpart(of: thread, account: account) {
                    PersonHeader(person: person, account: account)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if Platform.isMac {
                macBar
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                // The pill for a send in progress or an undo floats above
                // the bars, as it does above the bar between the screens.
                // On the Mac the list beside the thread already shows it.
                if !Platform.isMac {
                    RetractBannerView()
                }
                VStack(spacing: MinusEmailSpacing.sm) {
                    if isReplyingInline {
                        inlineComposer
                        // The Mac has the room to keep the actions under
                        // the reply being written.
                        if Platform.isMac {
                            actionBar
                        }
                    } else {
                        replyPill
                        actionBar
                    }
                }
                .padding(.horizontal, Platform.isMac ? MacBar.margin : MinusEmailSpacing.lg)
                .padding(.top, MinusEmailSpacing.sm)
                // A Mac window has no strip under the bars, as the phone
                // has for its home indicator.
                .padding(.bottom, Platform.isMac ? MacBar.footPadding : MinusEmailSpacing.xs)
            }
        }
        .snoozeChooser(threadID: $snoozeThreadID) {
            // Back to the list: the thread is leaving the inbox.
            model.path = []
        }
        .onChange(of: thread?.id, initial: true) { _, _ in
            threadArrived()
        }
        .task(id: threadID) {
            // Every time, not only the first: a cached copy shows at once, and
            // this picks up new replies and marks the thread read again.
            await model.open(threadID: threadID)
            await model.findUnsubscribe(threadID: threadID)
        }
        // What was typed here before and not sent is back in the box.
        .onChange(of: model.inlineReply(for: threadID), initial: true) { _, saved in
            restoreInline(saved)
        }
        // The model saves it a moment after the last change, and at once
        // when the thread is left: this screen's own state does not outlive
        // the screen.
        .onChange(of: inlineText) { _, text in
            if !text.isEmpty {
                inlineTextIsSettled = true
            }
            model.inlineReplyChanged(text, html: inlineHTML, threadID: threadID, all: mode == .replyAll)
        }
        // Formatting alone changed: the words are the same.
        .onChange(of: inlineHTML) { _, html in
            guard !inlineText.isEmpty else { return }
            model.inlineReplyChanged(inlineText, html: html, threadID: threadID, all: mode == .replyAll)
        }
        .onDisappear {
            model.leaveInlineReply(inlineText, html: inlineHTML, threadID: threadID, all: mode == .replyAll)
        }
        .onChange(of: model.keyRequest) { _, request in
            carryOut(request)
        }
    }

    /// The subject, first in what scrolls. It carries the mark by which
    /// the keys find the scroll view.
    private func subjectLine(_ subject: String) -> some View {
        Text(subject.isEmpty ? "(No subject)" : subject)
            .minusEmailType(MinusEmailTypography.title)
            .foregroundColor(palette.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, MinusEmailSpacing.xl)
            .background(ScrollHandleAnchor(handle: scroll).frame(width: 0, height: 0))
    }

    /// Carries out what a key asked for, when it is about this thread.
    private func carryOut(_ request: MobileKeyRequest?) {
        guard let request, model.path.last == threadID else { return }
        switch request {
        case .snooze(let id) where id == threadID:
            snoozeThreadID = threadID
        case .reply(let id) where id == threadID:
            if thread != nil {
                begin(mode)
            }
        case .scrollThread(let step, let page):
            // At the end a row key goes on to the next thread, but not
            // while it is rolling the page: the end is then where it stops.
            let lately = scroll.movedLately
            if !scroll.nudge(step, page ? .page : .step), !page, !lately {
                model.threadHasNoMore(inDirection: step)
            }
        case .closeThread:
            // Escape steps back once: out of the reply, then out of the
            // thread.
            if isReplyingInline {
                inlineFocused = false
                isReplyingInline = false
            } else {
                // Back in the list the keys are on the row just read.
                model.keyCursor = threadID
                model.path = []
            }
        default:
            return
        }
        model.keyRequest = nil
    }

    /// The Mac's bar over the thread: who it is with, and the button that
    /// closes the panel, at the margins the list's bar keeps.
    private var macBar: some View {
        ZStack {
            if let thread, let person = MobileFormatting.counterpart(of: thread, account: account) {
                PersonHeader(person: person, account: account)
                    .padding(.horizontal, MacBar.buttonSize + MinusEmailSpacing.sm)
            }
            HStack {
                Spacer(minLength: 0)
                MacBarButton(systemImage: "xmark", label: "Close thread") {
                    model.path = []
                }
            }
        }
        .frame(minHeight: MacBar.buttonSize)
        .padding(.horizontal, MacBar.margin)
        .padding(.top, MacBar.topPadding)
        .padding(.bottom, MacBar.bottomPadding)
        .background(MacBarBackground(floating: true))
    }

    private func restoreInline(_ saved: SavedDraft?) {
        guard let saved, !inlineTextIsSettled, inlineText.isEmpty, !isReplyingInline else { return }
        inlineTextIsSettled = true
        chosenMode = saved.kind == .replyAll ? .replyAll : .reply
        inlineHTML = saved.draft.bodyHtml
        inlineText = saved.draft.bodyText
    }

    func toggle(_ id: String) {
        if toggled.contains(id) {
            toggled.remove(id)
        } else {
            toggled.insert(id)
        }
    }

    // MARK: - Actions

    private var actionBar: some View {
        HStack(spacing: 0) {
            BarButton(systemImage: "envelope.badge", label: "Mark unread") {
                Task { await model.markUnread(threadID: threadID) }
            }
            BarButton(systemImage: "clock", label: "Snooze") {
                snoozeThreadID = threadID
            }
            if model.openThreadIsInInbox(threadID) {
                BarButton(systemImage: "archivebox", label: "Archive") {
                    Haptics.firm()
                    model.path = []
                    Task { await model.archive(threadID: threadID) }
                }
            } else {
                BarButton(systemImage: "tray.and.arrow.down", label: "Move to Inbox") {
                    model.path = []
                    Task { await model.moveToInbox(threadIDs: [threadID]) }
                }
            }
            BarButton(
                systemImage: thread?.starred == true ? "star.fill" : "star",
                label: thread?.starred == true ? "Unstar" : "Star"
            ) {
                Task { await model.toggleStar(threadID: threadID) }
            }
            Menu {
                if model.unsubscribes[threadID] != nil {
                    Button {
                        asksUnsubscribe = true
                    } label: {
                        Label("Unsubscribe", systemImage: "hand.raised")
                    }
                }
                if model.isSpam(threadID: threadID) {
                    Button {
                        Task { await model.setSpam(false, threadIDs: [threadID]) }
                    } label: {
                        Label("Not spam", systemImage: "tray.and.arrow.down")
                    }
                } else {
                    Button {
                        Haptics.firm()
                        Task { await model.setSpam(true, threadIDs: [threadID]) }
                    } label: {
                        Label("Report spam", systemImage: "exclamationmark.octagon")
                    }
                }
                Button(role: .destructive) {
                    Haptics.firm()
                    model.path = []
                    Task { await model.trash(threadID: threadID) }
                } label: {
                    Label("Move to trash", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .symbolSize(MinusEmailIconSize.medium)
                    .foregroundColor(palette.textPrimary.color)
                    .frame(maxWidth: .infinity)
                    .frame(height: MinusEmailBar.actionHeight.value)
                    .contentShape(Rectangle())
            }
            .bareMenu()
            .accessibilityLabel("More")
        }
        .floatingBar(palette)
        .disabled(thread == nil)
        .alert(unsubscribeTitle, isPresented: $asksUnsubscribe) {
            Button(unsubscribeOpensPage ? "Open the page" : "Unsubscribe") {
                Task {
                    if let page = await model.unsubscribe(threadID: threadID) {
                        openURL(page)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(unsubscribeOpensPage
                ? "This sender only offers a web page for it. It opens in your browser."
                : "The sender is told to stop sending you this mailing.")
        }
    }
}

extension ThreadScreen {
    fileprivate var unsubscribeOpensPage: Bool {
        if case .page? = model.unsubscribes[threadID]?.way {
            return true
        }
        return false
    }

    fileprivate var unsubscribeTitle: String {
        let from = model.thread(for: threadID)?.messages.last?.from
        let name = from?.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return "Unsubscribe from \(name.isEmpty ? (from?.email ?? "this sender") : name)?"
    }
}
