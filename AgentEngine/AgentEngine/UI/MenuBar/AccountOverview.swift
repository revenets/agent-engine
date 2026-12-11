import SwiftUI

/// One card of the menu bar overview: a Claude account or Codex, with its agents and plan limits.
struct AccountSlot: Identifiable, Equatable {
    let providerID: ProviderID
    let accountID: String?
    let title: String
    var id: String { "\(providerID.rawValue)/\(accountID ?? "")" }

    /// Every configured Claude account plus Codex, whether or not an agent is running.
    static func all(accounts: [ClaudeAccount] = ClaudeAccounts.all()) -> [AccountSlot] {
        let claude = accounts.map { account -> AccountSlot in
            let accountID = account.accountID()
            let label = ClaudeAccounts.label(accountID: accountID)
            return AccountSlot(providerID: .claude, accountID: accountID,
                               title: label.map { "\(ProviderID.claude.displayName) · \($0)" } ?? ProviderID.claude.displayName)
        }
        return claude + [AccountSlot(providerID: .codex, accountID: nil, title: ProviderID.codex.displayName)]
    }

    func sessions(in all: [AgentSession], usage: UsageStore) -> [AgentSession] {
        all.filter { $0.id.providerID == providerID && usage.accountID(for: $0.id) == accountID }
    }
}

/// Fixed-height summary of one account. Agents that need the user stand out; the rest is a count.
struct AccountCard: View {
    let slot: AccountSlot
    let sessions: [AgentSession]
    let limits: SessionUsage?
    var isSelected = false
    let now: Date
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let status = status
        Button(action: action) {
            HStack(spacing: 10) {
                ProviderIcon(provider: slot.providerID)
                    .opacity(sessions.isEmpty ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: slot.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: status.text)
                            .font(.system(size: 11, weight: status.needsYou ? .semibold : .regular))
                            .foregroundStyle(status.needsYou ? Color.orange : .secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 12) {
                        LimitMeter(label: "5h", window: limits?.fiveHour, now: now)
                        LimitMeter(label: "7d", window: limits?.sevenDay, now: now)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(sessions.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, 10)
            .frame(height: 56)
            .frame(maxWidth: .infinity)
            .background(isSelected || isHovered ? Color.primary.opacity(0.10) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if status.needsYou {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.orange.opacity(0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sessions.isEmpty)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }

    private var status: (text: String, needsYou: Bool) {
        let needYou = sessions.filter(\.needsAction).count
        let working = sessions.filter { $0.displayState == .running }.count
        var parts: [String] = []
        if needYou > 0 { parts.append("\(needYou) need\(needYou == 1 ? "s" : "") you") }
        if working > 0 { parts.append("\(working) working") }
        if parts.isEmpty { parts.append(sessions.isEmpty ? "Idle" : "\(sessions.count) quiet") }
        return (parts.joined(separator: " · "), needYou > 0)
    }
}

/// A thin usage bar with its percentage. Empty when the window is unknown or has already reset.
private struct LimitMeter: View {
    let label: String
    let window: SessionUsage.Window?
    let now: Date

    var body: some View {
        let used = window.flatMap { $0.resetsAt > now ? $0.usedPercent : nil }
        HStack(spacing: 5) {
            Text(verbatim: label).font(.system(size: 10)).foregroundStyle(.secondary)
            Capsule().fill(Color.primary.opacity(0.12))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule().fill(color(for: used ?? 0))
                            .frame(width: proxy.size.width * min(max((used ?? 0) / 100, 0), 1))
                    }
                }
            Text(verbatim: used.flatMap(SessionUsage.roundedPercentage).map { "\($0)%" } ?? "–")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .trailing)
        }
    }

    private func color(for percent: Double) -> Color {
        percent >= 90 ? .red : percent >= 70 ? .orange : .accentColor
    }
}
