import SwiftUI
import Foundation

/// Hermes usage tile: month-to-date tokens, estimated cost, and active
/// sessions — the three numbers a local-agent operator budgets around.
/// Hermes has no "percent of quota", so unlike the Claude/Codex/Grok
/// windows this is a stat readout rather than a percentage ring.
struct HermesUsageTile: View {
    let color: Color
    let style: ChartStyle
    let seed: Int
    @ObservedObject private var store = HermesUsageStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let snap = store.snapshot {
                stat(label: L10n.tr("Tokens (MTD)"), value: formatTokens(snap.monthToDateTokens))
                stat(label: L10n.tr("Cost (MTD)"), value: formatCost(snap.monthToDateCostUSD, estimated: snap.costIsEstimated))
                stat(label: L10n.tr("Active sessions"), value: "\(snap.activeSessions)")
                if let model = snap.topModel, !model.isEmpty {
                    Text(model)
                        .font(.system(size: 9, weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.40))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else if let err = store.errorCaption {
                Text(L10n.tr(err))
                    .font(Typography.label)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            } else {
                Text(L10n.tr("Syncing…"))
                    .font(Typography.label)
                    .foregroundStyle(.white.opacity(0.36))
            }
        }
        .id(style)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 12)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("Hermes")
                .font(Typography.providerTitle)
                .foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 0)
        }
    }

    private func stat(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(Typography.label)
                .foregroundStyle(.white.opacity(0.45))
            Spacer(minLength: 4)
            Text(value)
                .font(Typography.bodyNumber)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
        }
    }

    private func formatTokens(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1_000_000_000 { return String(format: "%.2fB", d / 1_000_000_000) }
        if d >= 1_000_000 { return String(format: "%.2fM", d / 1_000_000) }
        if d >= 1_000 { return String(format: "%.1fK", d / 1_000) }
        return "\(n)"
    }

    private func formatCost(_ usd: Double, estimated: Bool) -> String {
        let prefix = estimated ? "~" : ""
        guard usd > 0 else { return "\(prefix)$0.00" }
        if usd >= 100 { return String(format: "\(prefix)$%.0f", usd) }
        return String(format: "\(prefix)$%.2f", usd)
    }
}
