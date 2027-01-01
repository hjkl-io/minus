import MinusEmailDesign
import Foundation
import MinusEmailCore
import MinusEmailIOS
import SwiftUI

struct LatencyScreen: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if model.latencyLines.isEmpty {
                VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
                    Text("No samples yet.")
                        .minusEmailType(MinusEmailTypography.headline)
                        .foregroundColor(palette.textPrimary.color)
                    Text("Open threads, search, and triage on this device. How long each took appears here.")
                        .minusEmailType(MinusEmailTypography.body)
                        .foregroundColor(palette.textSecondary.color)
                }
                .padding(.vertical, MinusEmailSpacing.xl)
                .listRowSeparator(.hidden)
                .listRowBackground(palette.background.color)
            }

            ForEach(model.latencyLines, id: \.budget) { line in
                VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
                    HStack {
                        Text(label(for: line.budget))
                            .minusEmailType(MinusEmailTypography.callout)
                            .foregroundColor(palette.textPrimary.color)
                        Spacer()
                        Text(line.passes ? "PASS" : "FAIL")
                            .minusEmailType(MinusEmailTypography.caption)
                            .foregroundColor(line.passes ? palette.accent.color : palette.danger.color)
                    }
                    Text(String(
                        format: "p50 %.1f ms · p95 %.1f ms · budget %.0f ms · n=%d",
                        line.p50Milliseconds,
                        line.p95Milliseconds,
                        line.thresholdMilliseconds,
                        line.count
                    ))
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.textSecondary.color)
                    .font(.system(.footnote, design: .monospaced))
                }
                .padding(.vertical, MinusEmailSpacing.xxs)
                .listRowSeparator(.hidden)
                .listRowBackground(palette.background.color)
            }
        }
        .listStyle(.plain)
        .minusEmailListBackground(palette)
        .navigationTitle("Latency")
        .task {
            await model.loadLatency()
        }
        // The Mac's window has no bar to carry the way back.
        .macTopBar {
            HStack {
                MacBarButton(systemImage: "chevron.left", label: "Back") {
                    dismiss()
                }
                Text("Latency")
                    .minusEmailType(MinusEmailTypography.headline)
                    .foregroundColor(palette.textPrimary.color)
                Spacer(minLength: 0)
                MacBarButton(systemImage: "arrow.clockwise", label: "Refresh") {
                    Task { await model.loadLatency() }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.loadLatency() }
                } label: {
                    Image(systemName: "arrow.clockwise").barSymbol(palette)
                }
                .accessibilityLabel("Refresh")
            }
        }
    }

    private func label(for budget: LatencyBudget) -> String {
        switch budget {
        case .coldStart: return "Cold start"
        case .warmStart: return "Warm start"
        case .threadOpen: return "Thread open (cache)"
        case .triageServerConfirm: return "Triage server confirm"
        case .paletteOpen: return "Palette open"
        case .paletteFilter: return "Palette filter"
        case .search: return "Full-mailbox search"
        case .sendOptimistic: return "Optimistic send"
        case .liveUpdate: return "Live update (push)"
        case .notificationDelivery: return "Notification delivery"
        }
    }
}
