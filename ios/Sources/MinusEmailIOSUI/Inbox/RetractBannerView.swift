import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The small glass pills that float above the bottom bars: a message kept
/// as a draft when the composer closed ("Draft saved  Delete"), an archive,
/// a trash or a snooze that can still be taken back ("Archived  Undo"), and
/// a message just sent, while it can be taken back ("Sent  Undo"). They are the one thing on
/// screen that animates, and only to show that state changed.
struct RetractBannerView: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if model.savedDraftID != nil {
                pill {
                    Text("Draft saved")
                        .minusEmailType(MinusEmailTypography.callout)
                        .foregroundColor(palette.textPrimary.color)
                        .lineLimit(1)
                    deleteDraftButton
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let undo = model.triageUndo {
                pill {
                    Text(undo.title)
                        .minusEmailType(MinusEmailTypography.callout)
                        .foregroundColor(palette.textPrimary.color)
                        .lineLimit(1)
                    undoButton(hint: "Puts the mail back where it was.") {
                        Task { await model.undoTriage() }
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let banner = model.banner {
                pill {
                    VStack(alignment: .center, spacing: 0) {
                        Text(banner.title)
                            .minusEmailType(MinusEmailTypography.callout)
                            .monospacedDigit()
                            .foregroundColor(banner.tone == .failed ? palette.danger.color : palette.textPrimary.color)
                            .lineLimit(1)
                        if let failure = banner.failureNote {
                            Text(failure)
                                .minusEmailType(MinusEmailTypography.footnote)
                                .foregroundColor(palette.textSecondary.color)
                                .lineLimit(1)
                        }
                    }
                    if banner.actionTitle != nil {
                        undoButton(hint: "Takes the message back before it leaves.") {
                            Task { await model.retractBanner() }
                        }
                    }
                    if banner.canDismiss {
                        Button {
                            model.dismissBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .symbolSize(MinusEmailIconSize.tiny, weight: .semibold)
                                .foregroundColor(palette.textTertiary.color)
                                .frame(width: MinusEmailSpacing.xxl, height: MinusEmailControlSize.medium)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, MinusEmailSpacing.lg)
        // Only a change of state animates, not every tick of the count.
        .animation(
            reduceMotion ? nil : .easeOut(duration: MinusEmailMotion.standard),
            value: model.banner?.tone
        )
        .animation(
            reduceMotion ? nil : .easeOut(duration: MinusEmailMotion.standard),
            value: model.banner?.record.id
        )
        .animation(
            reduceMotion ? nil : .easeOut(duration: MinusEmailMotion.standard),
            value: model.triageUndo
        )
        .animation(
            reduceMotion ? nil : .easeOut(duration: MinusEmailMotion.standard),
            value: model.savedDraftID
        )
    }

    /// One pill, as wide as what it says, in the middle of the screen, and
    /// lower than the bars it floats above (36 points to their 48 and 52).
    private func pill<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: MinusEmailSpacing.md) {
            content()
        }
        .padding(.horizontal, MinusEmailSpacing.xl)
        .frame(minHeight: MinusEmailControlSize.medium)
        .glassBar(palette)
        .padding(.bottom, MinusEmailSpacing.xs)
    }

    /// Not felt through the phone: keeping or deleting a draft is not one
    /// of the moments `Haptics` is for.
    private var deleteDraftButton: some View {
        Button {
            model.deleteSavedDraft()
        } label: {
            Text("Delete")
                .font(MinusEmailTypography.callout.font)
                .fontWeight(.semibold)
                .foregroundColor(palette.accent.color)
                .frame(minHeight: MinusEmailControlSize.medium)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Deletes the draft that was just saved.")
    }

    private func undoButton(hint: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Text("Undo")
                .font(MinusEmailTypography.callout.font)
                .fontWeight(.semibold)
                .foregroundColor(palette.accent.color)
                .frame(minHeight: MinusEmailControlSize.medium)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint)
    }
}
