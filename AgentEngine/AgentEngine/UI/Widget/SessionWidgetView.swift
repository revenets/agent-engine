import SwiftUI

struct SessionWidgetView: View {
    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var usage: UsageStore
    let onSelect: (AgentSession) -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(store.sortedSessions) { session in
                SessionRow(session: session,
                           limitText: usage.limitText(for: session.id),
                           detailText: usage.detailText(for: session.id),
                           action: { onSelect(session) },
                           onMarkHandled: session.needsAction ? { store.markHandled(session.id) } : nil)
            }
        }
        .padding(6)
        .frame(width: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.12))
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in onDragChanged() }
                .onEnded { _ in onDragEnded() }
        )
    }
}

struct SessionRow: View {
    let session: AgentSession
    /// The 5-hour plan window, shown before the status.
    var limitText: String?
    /// Context and weekly usage, shown on a third line.
    var detailText: String?
    let action: () -> Void
    var onMarkHandled: (() -> Void)?
    var onRemove: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 10) {
                    ProviderIcon(provider: session.id.providerID)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.projectName)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let detailText {
                            Text(detailText)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if session.needsAction {
                        AttentionDot(color: session.state == .failed ? .red : .orange,
                                     isBlinking: !session.isAcknowledged)
                    } else if session.state == .completed {
                        AttentionDot(color: .green, isBlinking: false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(session.projectName), \(session.id.providerID.displayName), \(session.state.displayName)")
            .accessibilityHint("Opens the terminal running this agent")

            if isHovered {
                if let onMarkHandled, session.state != .idle {
                    RowActionButton(systemImage: "checkmark.circle", help: "Mark handled", action: onMarkHandled)
                }
                if let onRemove {
                    RowActionButton(systemImage: "xmark.circle", help: "Remove from list", action: onRemove)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(isHovered ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
    }

    private var subtitle: String {
        [limitText, session.state.displayName]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

private struct RowActionButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct AttentionDot: View {
    let color: Color
    let isBlinking: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .opacity(isDimmed ? 0.2 : 1)
            .task(id: isBlinking && !reduceMotion) {
                guard isBlinking, !reduceMotion else {
                    isDimmed = false
                    return
                }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(650))
                    withAnimation(.easeInOut(duration: 0.3)) { isDimmed.toggle() }
                }
                isDimmed = false
            }
            .accessibilityHidden(true)
    }
}

private struct ProviderIcon: View {
    let provider: ProviderID

    var body: some View {
        Group {
            if provider == .claude {
                Image("ProviderClaude").renderingMode(.template).resizable().scaledToFit()
            } else if provider == .codex {
                Image("ProviderCodex").renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName: "terminal").resizable().scaledToFit()
            }
        }
        .foregroundStyle(.primary)
        .frame(width: 20, height: 20)
    }
}

extension ProviderID {
    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        default: rawValue
        }
    }
}

extension AgentSessionState {
    var displayName: String {
        switch self {
        case .idle: "Idle"
        case .running: "Working"
        case .completed: "Done"
        case .waiting: "Waiting for you"
        case .approvalRequired: "Needs approval"
        case .failed: "Failed"
        case .disconnected: "Disconnected"
        }
    }
}
