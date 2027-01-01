import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct UnreadDot: View {
    @Environment(\.minusEmailPalette) private var palette

    var body: some View {
        Circle()
            .fill(palette.accent.color)
            .frame(width: MinusEmailMark.dot, height: MinusEmailMark.dot)
            .accessibilityLabel("Unread")
    }
}

struct QuietNote: View {
    @Environment(\.minusEmailPalette) private var palette
    let text: String
    let isError: Bool

    var body: some View {
        Text(text)
            .minusEmailType(MinusEmailTypography.footnote)
            .foregroundColor(isError ? palette.danger.color : palette.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MinusEmailSpacing.lg)
            .padding(.vertical, MinusEmailSpacing.sm)
            .background(palette.surface.color)
            .accessibilityAddTraits(isError ? .isStaticText : [])
    }
}

struct EmptyInboxView: View {
    @Environment(\.minusEmailPalette) private var palette
    @ObservedObject private var photo = InboxPhoto.shared
    let isDemo: Bool
    let isSearching: Bool
    /// False for the other mailboxes and labels, which are never "zero".
    var isInbox = true
    /// True when the list is switched to unread mail and all of it is read.
    var isUnreadOnly = false
    /// The week's photo may be shown behind an inbox with nothing in it.
    var showsPhoto = false
    /// The list of snoozed mail, which says what it is for.
    var isSnoozed = false
    let onRefresh: () -> Void
    /// Only an inbox that is truly empty has the photo: not a search with
    /// no matches, nor a list with everything read.
    private var wantsPhoto: Bool {
        showsPhoto && isInbox && !isSearching && !isUnreadOnly && !isDemo
    }

    /// The words are white once the photo is behind them.
    private var onPhoto: Bool {
        wantsPhoto && photo.image != nil
    }

    var body: some View {
        VStack(spacing: MinusEmailSpacing.xxl) {
            Text(headline)
                .minusEmailType(MinusEmailTypography.headline)
                .foregroundColor(onPhoto ? Color.white : palette.textPrimary.color)
            Text(message)
            .minusEmailType(MinusEmailTypography.body)
            .foregroundColor(onPhoto ? Color.white.opacity(MinusEmailOpacity.veil) : palette.textSecondary.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: MinusEmailLayout.readingMaxWidth)
            Button("Refresh", action: onRefresh)
                .buttonStyle(.bordered)
                .tint(onPhoto ? Color.white : palette.accent.color)
        }
        .shadow(onPhoto ? MinusEmailShadow.onPhoto : MinusEmailShadow.none)
        .padding(MinusEmailSpacing.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if wantsPhoto {
                InboxPhotoBackground()
            }
        }
    }

    private var headline: String {
        if isSearching { return "No matches." }
        if isUnreadOnly { return "All read." }
        if isSnoozed { return "Nothing snoozed." }
        return isInbox ? "Inbox zero." : "Nothing here."
    }

    private var message: String {
        if isSearching {
            return "No mail matches that search. Clear it to return to the inbox."
        }
        if isUnreadOnly {
            return "Nothing unread here. Switch back to see the rest."
        }
        if isSnoozed {
            return "Mail you snooze waits here and returns to your inbox at the time you chose."
        }
        if !isInbox {
            return "No mail on this device is filed here. Older mail may still turn up in a search."
        }
        if isDemo {
            return "This is the sample inbox. Triage a row to see the optimistic model, or reply to try the retract line."
        }
        return "Nothing is waiting. New mail appears here as soon as it arrives."
    }
}

/// A list with nothing in it that is not mail from the service: the
/// drafts, and the messages waiting to be sent. It says so in the middle
/// of the screen, as an empty mailbox does.
struct EmptyListNote: View {
    @Environment(\.minusEmailPalette) private var palette
    let headline: String
    let message: String

    var body: some View {
        VStack(spacing: MinusEmailSpacing.xxl) {
            Text(headline)
                .minusEmailType(MinusEmailTypography.headline)
                .foregroundColor(palette.textPrimary.color)
            Text(message)
                .minusEmailType(MinusEmailTypography.body)
                .foregroundColor(palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: MinusEmailLayout.readingMaxWidth)
        }
        .padding(MinusEmailSpacing.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        // The list under it still takes the pull that refreshes it.
        .allowsHitTesting(false)
    }
}

/// An account that has just signed in, before any of its mail is here: the
/// mailbox is being read, and nothing needs doing but to wait.
struct FirstLoadView: View {
    @Environment(\.minusEmailPalette) private var palette

    var body: some View {
        VStack(spacing: MinusEmailSpacing.xl) {
            ProgressView()
                .tint(palette.accent.color)
            Text("Getting your mail…")
                .minusEmailType(MinusEmailTypography.headline)
                .foregroundColor(palette.textPrimary.color)
            Text("The first time takes a minute or two. Your inbox will appear here by itself.")
                .minusEmailType(MinusEmailTypography.body)
                .foregroundColor(palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: MinusEmailLayout.readingMaxWidth)
        }
        .padding(MinusEmailSpacing.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct StatePill: View {
    @Environment(\.minusEmailPalette) private var palette
    let text: String
    let isFailure: Bool

    var body: some View {
        Text(text)
            .minusEmailType(MinusEmailTypography.caption)
            .foregroundColor(isFailure ? palette.danger.color : palette.textSecondary.color)
            .padding(.horizontal, MinusEmailSpacing.sm)
            .padding(.vertical, MinusEmailSpacing.xxs)
            .background(
                Capsule()
                    .fill(isFailure ? palette.danger.color.opacity(MinusEmailOpacity.tint) : palette.surface.color)
            )
    }
}

/// The lines every row in a list of mail is made of, whatever the row is: a
/// thread, a snoozed one, a draft, a message waiting to be sent. Who, with
/// what the row has to say about itself and its time at the end of the
/// line; the subject; and the start of the text.
struct MailRowLines<Trailing: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    let who: String
    let subject: String
    let preview: String
    /// Unread mail is set heavier.
    var strong = false
    var starred = false
    /// A preview that is a warning, not text from the message.
    var previewIsWarning = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: MinusEmailSpacing.sm) {
                Text(who)
                    .minusEmailType(MinusEmailTypography.callout)
                    .foregroundColor(palette.textPrimary.color)
                    .fontWeight(strong ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: MinusEmailSpacing.sm)
                trailing()
            }
            HStack(alignment: .firstTextBaseline, spacing: MinusEmailSpacing.xs) {
                if starred {
                    Image(systemName: "star.fill")
                        .symbolSize(MinusEmailIconSize.tiny, weight: .medium)
                        .foregroundColor(palette.accent.color)
                        .accessibilityLabel("Starred")
                }
                Text(subject)
                    .minusEmailType(MinusEmailTypography.body)
                    .foregroundColor(palette.textPrimary.color)
                    .fontWeight(strong ? .semibold : .regular)
                    .lineLimit(1)
            }
            if !preview.isEmpty {
                Text(preview)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(previewIsWarning ? palette.danger.color : palette.textSecondary.color)
                    .lineLimit(2)
            }
        }
    }
}

/// The time at the end of a row's first line: when its mail came, or, for a
/// time still ahead (a snooze ending, a message due to leave), a clock and
/// that time in the accent colour.
struct RowTime: View {
    @Environment(\.minusEmailPalette) private var palette
    let text: String
    var isAhead = false

    var body: some View {
        if isAhead {
            Label(text, systemImage: "clock")
                .labelStyle(.titleAndIcon)
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.accent.color)
                .lineLimit(1)
        } else {
            Text(text)
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.textTertiary.color)
                .lineLimit(1)
        }
    }
}

struct ThreadRow: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    let thread: ThreadSummary
    /// Nil outside selection; otherwise whether this row is picked.
    var selected: Bool?
    /// The account the thread belongs to, in the combined inbox: read out,
    /// and shown as a line of its colour down the row's edge.
    var account: String?

    /// In the Snoozed list the time a thread returns replaces its date.
    private var showsSnooze: Bool {
        model.mailboxView == .snoozed && !model.isSearching
    }

    /// Under a label a row can be in the inbox or out of it, and the left
    /// swipe does the opposite for each. The tag says which.
    private var showsInboxTag: Bool {
        model.mailboxView != .inbox
            && model.mailboxView != .trash
            && !model.isSearching
            && model.inboxThreadIDs.contains(thread.id)
    }

    var body: some View {
        HStack(alignment: .top, spacing: MinusEmailSpacing.sm) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .symbolSize(MinusEmailIconSize.large)
                    .foregroundColor(selected ? palette.accent.color : palette.textTertiary.color)
                    .padding(.top, MinusEmailSpacing.xxs)
                    .accessibilityHidden(true)
            }
            MailRowLines(
                who: MobileFormatting.senderLine(thread.participants, account: model.identity),
                subject: thread.subject.isEmpty ? "(No subject)" : thread.subject,
                preview: PreviewText.withoutFiller(thread.snippet),
                strong: thread.unread,
                starred: thread.starred
            ) {
                if showsInboxTag {
                    StatePill(text: "Inbox", isFailure: false)
                }
                if showsSnooze, let until = model.snoozeTimes[thread.id] {
                    RowTime(text: MobileFormatting.scheduleLabel(until), isAhead: true)
                } else {
                    RowTime(text: MobileFormatting.listRowDate(thread.minusEmailDate))
                }
            }
            // The dot sits in the margin, level with the sender, so the
            // text of read and unread rows starts on one line with the
            // search field. While selecting, the circle has that place.
            .overlay(alignment: .topLeading) {
                if thread.unread, selected == nil {
                    UnreadDot()
                        .offset(x: -(Platform.listMargin + MinusEmailMark.dot) / 2, y: MinusEmailMark.dotDrop.value)
                }
            }
        }
        .padding(.vertical, MinusEmailSpacing.sm)
        .contentShape(Rectangle())
        // The colour down the row's edge says whose it is; this says it
        // aloud.
        .accessibilityHint(account.map { "In \($0)" } ?? "")
    }
}

/// Taps felt through the phone, asked of the system directly at the moment
/// of the action. Four kinds of moment have one, and each kind always feels
/// the same:
///
/// - a gesture reaches the point where it will act, or a hold is recognised
///   (a row swipe, a hold to select, a hold on the calendar): `firm`;
/// - something leaves or is sent (archive, snooze, trash, send): `firm`,
///   once for the action however it was started;
/// - a step between discrete things (the next day, another main screen,
///   Undo): `light`;
/// - a send that failed: `failed`.
///
/// Nothing else has one. Opening, going back, scrolling, menus, sheets and
/// switches show what happened on the screen, and that is their feedback.
@MainActor
enum Haptics {
    /// Something went wrong and needs attention.
    static func failed() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }

    /// A step from one thing to the next.
    static func light() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    /// An action that will be, or has just been, carried out.
    static func firm() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }
}
