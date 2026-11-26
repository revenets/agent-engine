import SwiftUI

struct SessionWidgetView: View {
    static let baseWidth: CGFloat = 280

    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var usage: UsageStore
    @AppStorage(SessionWidgetController.scaleKey) private var scale = 1.0
    @State private var isHovered = false
    let onSelect: (AgentSession) -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void
    let onResizeChanged: () -> Void
    let onResizeEnded: () -> Void

    var body: some View {
        let scale = CGFloat(self.scale)
        VStack(alignment: .leading, spacing: 2 * scale) {
            ForEach(store.sortedSessions) { session in
                SessionRow(session: session,
                           limitText: usage.limitText(for: session.id),
                           detailText: usage.detailText(for: session.id),
                           action: { onSelect(session) },
                           onMarkHandled: session.needsAction ? { store.markHandled(session.id) } : nil)
            }
        }
        .padding(6 * scale)
        .frame(width: Self.baseWidth * scale)
        .environment(\.widgetScale, scale)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14 * scale, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
                .strokeBorder(.white.opacity(0.12))
        }
        .overlay(alignment: .bottomTrailing) {
            ResizeGrip()
                .opacity(isHovered ? 1 : 0)
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { _ in onResizeChanged() }
                        .onEnded { _ in onResizeEnded() }
                )
        }
        .onHover { isHovered = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in onDragChanged() }
                .onEnded { _ in onDragEnded() }
        )
    }
}

private struct ResizeGrip: View {
    var body: some View {
        Canvas { context, size in
            for inset in [3.0, 7.0] {
                var line = Path()
                line.move(to: CGPoint(x: size.width - 3, y: inset))
                line.addLine(to: CGPoint(x: inset, y: size.height - 3))
                context.stroke(line, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
        }
        .frame(width: 14, height: 14)
        .padding(4)
        .contentShape(Rectangle())
        .help("Drag to resize")
        .accessibilityHidden(true)
    }
}

private struct WidgetScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// Multiplier for the widget's fonts and metrics; the menu-bar list uses the default of 1.
    var widgetScale: CGFloat {
        get { self[WidgetScaleKey.self] }
        set { self[WidgetScaleKey.self] = newValue }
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

    @Environment(\.widgetScale) private var scale
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6 * scale) {
            Button(action: action) {
                HStack(spacing: 10 * scale) {
                    ProviderIcon(provider: session.id.providerID)
                    VStack(alignment: .leading, spacing: 1 * scale) {
                        Text(session.projectName)
                            .font(.system(size: 12 * scale, weight: .semibold))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 11 * scale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let detailText {
                            Text(detailText)
                                .font(.system(size: 10 * scale))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4 * scale)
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
        .padding(.horizontal, 8 * scale)
        .padding(.vertical, 6 * scale)
        .background(isHovered ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 8 * scale, style: .continuous))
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

    @Environment(\.widgetScale) private var scale

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13 * scale))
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
    @Environment(\.widgetScale) private var scale
    @State private var isDimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9 * scale, height: 9 * scale)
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

    @Environment(\.widgetScale) private var scale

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
        .frame(width: 20 * scale, height: 20 * scale)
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
