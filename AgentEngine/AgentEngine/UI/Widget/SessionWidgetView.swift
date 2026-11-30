import Combine
import SwiftUI

/// Hover over the floating panel. Owned by the window controller, because the panel never becomes
/// the active app and SwiftUI's own hover tracking doesn't run there.
@MainActor
final class WidgetHoverState: ObservableObject {
    /// Set by the window controller: true while the pointer is over the list, false again after it
    /// leaves or after the list has stayed open for 10 seconds.
    @Published var isExpanded = false
}

struct SessionWidgetView: View {
    static let baseWidth: CGFloat = 280

    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var usage: UsageStore
    @EnvironmentObject private var hover: WidgetHoverState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SessionWidgetController.scaleKey) private var scale = 1.0
    @AppStorage(SessionWidgetController.collapsesAutomaticallyKey) private var collapsesAutomatically = false
    let onSelect: (AgentSession) -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    private var isExpanded: Bool { !collapsesAutomatically || hover.isExpanded }

    var body: some View {
        // The countdown only moves if the view redraws; one tick a second while a limit is exhausted.
        if usage.showsFiveHourCountdown {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(now: context.date)
            }
        } else {
            content(now: .now)
        }
    }

    private func content(now: Date) -> some View {
        let scale = CGFloat(self.scale)
        let expanded = isExpanded
        return VStack(alignment: .leading, spacing: 2 * scale) {
            ForEach(store.sortedSessions) { session in
                SessionRow(session: session,
                           limitText: usage.limitText(for: session.id, now: now),
                           countdownText: usage.countdownText(for: session.id, now: now),
                           detailText: usage.detailText(for: session.id, now: now),
                           isCompact: !expanded,
                           action: { onSelect(session) },
                           onMarkHandled: session.needsAction ? { store.markHandled(session.id) } : nil)
            }
        }
        .padding(6 * scale)
        .frame(width: Self.baseWidth * scale, alignment: .leading)
        .environment(\.widgetScale, scale)
        .animation(reduceMotion ? nil : .easeInOut(duration: SessionWidgetController.hoverAnimationDuration), value: expanded)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14 * scale, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
                .strokeBorder(.white.opacity(0.12))
        }
        .clipShape(RoundedRectangle(cornerRadius: 14 * scale, style: .continuous))
        .simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in onDragChanged() }
                .onEnded { _ in onDragEnded() }
        )
    }
}

private extension View {
    /// Hides one text line by clipping it away, so the glyphs keep their size instead of being squeezed.
    func lineVisible(_ visible: Bool, height: CGFloat) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .frame(height: visible ? height : 0, alignment: .top)
            .clipped()
            .opacity(visible ? 1 : 0)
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
    /// Time until an exhausted 5-hour window resets, shown in its own highlighted line.
    var countdownText: String?
    /// Context and weekly usage, shown on its own line.
    var detailText: String?
    /// Icon, name and status on one line. The menu-bar list is never compact.
    var isCompact = false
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
                        HStack(spacing: 6 * scale) {
                            Text(session.projectName)
                                .font(.system(size: 12 * scale, weight: .semibold))
                                .lineLimit(1)
                            statusText
                                .font(.system(size: 11 * scale))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .frame(width: isCompact ? nil : 0, alignment: .leading)
                                .clipped()
                                .opacity(isCompact ? 1 : 0)
                        }
                        subtitle
                            .font(.system(size: 11 * scale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(rowHelp)
                            .lineVisible(!isCompact, height: 15 * scale)
                        if let detailText {
                            Text(detailText)
                                .font(.system(size: 10 * scale))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .lineVisible(!isCompact, height: 13 * scale)
                        }
                    }
                    Spacer(minLength: 4 * scale)
                    attention
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("Opens the terminal running this agent")

            if isHovered, !isCompact {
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

    @ViewBuilder private var attention: some View {
        if session.needsAction {
            AttentionDot(color: session.state == .failed ? .red : .orange,
                         isBlinking: !session.isAcknowledged)
        } else if session.state == .completed {
            AttentionDot(color: .green, isBlinking: false)
        }
    }

    /// Status, with the background-task count on the same line so the row does not grow.
    private var statusText: Text {
        guard session.backgroundTaskCount > 0 else { return Text(session.state.displayName) }
        return Text(session.state.displayName) + Text(" · \(session.backgroundTaskCount) background")
    }

    /// With the 5-hour limit full, the countdown takes the percentage's place and keeps its own color.
    private var subtitle: Text {
        guard let countdownText else {
            return limitText.map { Text("\($0) · ") + statusText } ?? statusText
        }
        return Text("5h resets in \(countdownText)").foregroundStyle(.orange).fontWeight(.medium)
            + Text(" · ") + statusText
    }

    private var rowHelp: String {
        var parts: [String] = []
        if let countdownText {
            parts.append("The 5-hour usage limit is full. It resets in \(countdownText).")
        }
        switch session.backgroundTaskCount {
        case 1: parts.append("1 background task still running.")
        case let count where count > 1: parts.append("\(count) background tasks still running.")
        default: break
        }
        return parts.joined(separator: " ")
    }

    private var accessibilityLabel: String {
        var parts = [session.projectName, session.id.providerID.displayName, session.state.displayName]
        if let countdownText { parts.append("5-hour limit resets in \(countdownText)") }
        if session.backgroundTaskCount > 0 {
            parts.append("\(session.backgroundTaskCount) background tasks")
        }
        return parts.joined(separator: ", ")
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
