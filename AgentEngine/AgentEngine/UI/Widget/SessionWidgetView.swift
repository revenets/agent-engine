import AppKit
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
    /// Provider name plus the 5-hour and 7-day limits.
    static let baseWidth: CGFloat = 280
    /// The same row once Claude's weekly Fable limit is shown beside them.
    static let fableWidth: CGFloat = 360
    /// "5h resets in 1:05:09 · 7d 100%" beside the provider name. The 7-day figure stays visible.
    static let countdownWidth: CGFloat = 320
    /// That countdown plus a Fable percentage.
    static let countdownFableWidth: CGFloat = 400

    static func width(showsCountdown: Bool, showsFable: Bool) -> CGFloat {
        switch (showsCountdown, showsFable) {
        case (true, true): countdownFableWidth
        case (true, false): countdownWidth
        case (false, true): fableWidth
        case (false, false): baseWidth
        }
    }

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
            // Recent output files can reveal shell launches between hooks.
            TimelineView(.periodic(from: .now, by: 5)) { context in
                content(now: context.date)
            }
        }
    }

    private func content(now: Date) -> some View {
        let scale = CGFloat(self.scale)
        let expanded = isExpanded
        let showsFable = expanded && store.sortedSessions.contains { usage.fableText(for: $0.id, now: now) != nil }
        let showsCountdown = expanded && usage.showsFiveHourCountdown
        let width = Self.width(showsCountdown: showsCountdown, showsFable: showsFable) * scale
        return SessionListView(
            sessions: store.sortedSessions,
            now: now,
            isCompact: !expanded,
            onSelect: onSelect,
            onMarkHandled: { store.markHandled($0) },
            markHandledOnlyWhenNeeded: true
        )
        .padding(6 * scale)
        .frame(width: width, alignment: .leading)
        .environment(\.widgetScale, scale)
        .animation(reduceMotion ? nil : .easeInOut(duration: SessionWidgetController.hoverAnimationDuration), value: expanded)
        .animation(reduceMotion ? nil : .easeInOut(duration: SessionWidgetController.hoverAnimationDuration), value: showsFable)
        .animation(reduceMotion ? nil : .easeInOut(duration: SessionWidgetController.hoverAnimationDuration), value: showsCountdown)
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

struct ProviderIcon: View {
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

/// One provider account's sessions, in the order they were given. Every account is its own section.
struct SessionGroups {
    struct Group: Identifiable {
        let providerID: ProviderID
        let accountID: String?
        let sessions: [AgentSession]
        var id: String { "\(providerID.rawValue)/\(accountID ?? "")" }
    }

    static func make(from sessions: [AgentSession], accountID: (SessionKey) -> String? = { _ in nil }) -> [Group] {
        struct Key: Hashable { let provider: ProviderID; let account: String? }
        var order: [Key] = []
        var buckets: [Key: [AgentSession]] = [:]
        for session in sessions {
            let key = Key(provider: session.id.providerID, account: accountID(session.id))
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(session)
        }
        return order.map { Group(providerID: $0.provider, accountID: $0.account, sessions: buckets[$0] ?? []) }
    }
}

/// The widget and the menu-bar list. Each provider is one section, with one agent or several.
struct SessionListView: View {
    let sessions: [AgentSession]
    let now: Date
    var isCompact = false
    let onSelect: (AgentSession) -> Void
    var onMarkHandled: ((SessionKey) -> Void)?
    /// The floating list offers "mark handled" only while that session is waiting on the user.
    var markHandledOnlyWhenNeeded = false
    var onRemove: ((SessionKey) -> Void)?

    @EnvironmentObject private var usage: UsageStore
    @Environment(\.widgetScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6 * scale) {
            ForEach(SessionGroups.make(from: sessions, accountID: usage.accountID(for:))) { group in
                ProviderSessionGroup(
                    sessions: group.sessions,
                    accountID: group.accountID,
                    now: now,
                    limitText: usage.limitText(for: group.sessions[0].id, now: now),
                    countdownText: usage.countdownText(for: group.sessions[0].id, now: now),
                    sevenDayText: usage.sevenDayText(for: group.sessions[0].id, now: now),
                    fableText: usage.fableText(for: group.sessions[0].id, now: now),
                    isCompact: isCompact,
                    onSelect: onSelect,
                    handledAction: handledAction(for:),
                    removeAction: removeAction(for:),
                    model: usage.model(for:),
                    contextPercent: { usage.contextPercent(for: $0) },
                    contextText: { usage.contextText(for: $0) }
                )
            }
        }
    }

    private func handledAction(for session: AgentSession) -> (() -> Void)? {
        guard let onMarkHandled else { return nil }
        if markHandledOnlyWhenNeeded, !session.needsAction { return nil }
        return { onMarkHandled(session.id) }
    }

    private func removeAction(for session: AgentSession) -> (() -> Void)? {
        guard let onRemove else { return nil }
        return { onRemove(session.id) }
    }
}

/// Icon and account-wide limits once, then one line per project with its own status and context.
private struct ProviderSessionGroup: View {
    let sessions: [AgentSession]
    var accountID: String?
    var now: Date
    var limitText: String?
    var countdownText: String?
    var sevenDayText: String?
    var fableText: String?
    var isCompact: Bool
    let onSelect: (AgentSession) -> Void
    let handledAction: (AgentSession) -> (() -> Void)?
    let removeAction: (AgentSession) -> (() -> Void)?
    let model: (SessionKey) -> String?
    let contextPercent: (SessionKey) -> Double?
    let contextText: (SessionKey) -> String?

    @Environment(\.widgetScale) private var scale

    private var provider: ProviderID { sessions[0].id.providerID }

    /// A tab attached to a daemon job is only a viewer. The job does the work, so its model is the one in use.
    private func workingBackgroundModel(of session: AgentSession) -> String? {
        session.claudeForks?.values
            .filter(\.isWorking)
            .sorted { $0.updatedAt > $1.updatedAt }
            .lazy.compactMap { fork in
                fork.sessionID.flatMap { model(SessionKey(providerID: .claude, externalSessionID: $0)) }
            }
            .first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1 * scale) {
            header
            ForEach(sessions) { session in
                GroupedSessionRow(
                    session: session,
                    now: now,
                    model: workingBackgroundModel(of: session) ?? model(session.id),
                    contextPercent: contextPercent(session.id),
                    contextText: contextText(session.id),
                    isCompact: isCompact,
                    action: { onSelect(session) },
                    onMarkHandled: handledAction(session),
                    onRemove: removeAction(session)
                )
            }
        }
        .padding(.vertical, 2 * scale)
    }

    private var header: some View {
        HStack(spacing: 10 * scale) {
            ProviderIcon(provider: provider)
            Text(title)
                .font(.system(size: 12 * scale, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8 * scale)
            if !isCompact, showsPlanLimits {
                planLimits
                    .font(.system(size: 11 * scale))
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help(planHelp)
            }
        }
        .padding(.horizontal, 8 * scale)
        .padding(.vertical, 2 * scale)
        .accessibilityElement(children: .combine)
    }

    /// "Claude" for the default account, "Claude · work" for `~/.claude-work`.
    private var title: String {
        guard provider == .claude, let label = ClaudeAccounts.label(accountID: accountID) else { return provider.displayName }
        return "\(provider.displayName) · \(label)"
    }

    private var showsPlanLimits: Bool {
        countdownText != nil || limitText != nil || sevenDayText != nil || fableText != nil
    }

    private var planLimits: Text {
        let rest = [sevenDayText, fableText].compactMap { $0 }.joined(separator: " · ")
        if let countdownText {
            let suffix = rest.isEmpty ? "" : " · \(rest)"
            return Text("5h resets in \(countdownText)").foregroundStyle(.orange).fontWeight(.medium)
                + Text(suffix).foregroundStyle(.secondary)
        }
        let parts = [limitText, rest.isEmpty ? nil : rest].compactMap { $0 }
        return Text(parts.joined(separator: " · ")).foregroundStyle(.secondary)
    }

    private var planHelp: String {
        guard let countdownText else { return "Account usage limits" }
        return "The 5-hour usage limit resets in \(countdownText)."
    }
}

/// One project inside a provider group. The context ring's meaning is its tooltip.
private struct GroupedSessionRow: View {
    let session: AgentSession
    var now: Date
    var model: String?
    var contextPercent: Double?
    var contextText: String?
    var isCompact: Bool
    let action: () -> Void
    var onMarkHandled: (() -> Void)?
    var onRemove: (() -> Void)?

    @Environment(\.widgetScale) private var scale
    @State private var isHovered = false

    var body: some View {
        let shellOutputs = ShellOutputFile.visibleOutputs(for: session, now: now)
        HStack(spacing: 6 * scale) {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 2 * scale) {
                    sessionHeadline
                    if let model {
                        Text(verbatim: model)
                            .font(.system(size: 10 * scale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(model)
                    }
                }
                .padding(.leading, 30 * scale)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(0)
            .accessibilityLabel(accessibilityLabel(shellCount: shellOutputs.count))
            .accessibilityHint("Opens the terminal running this agent")

            if session.backgroundTaskCount > 0 {
                BackgroundTaskBadge(count: session.backgroundTaskCount, tooltip: BackgroundTaskBadge.tip(for: session))
                    .layoutPriority(2)
            }
            if !shellOutputs.isEmpty {
                ShellTaskButton(count: shellOutputs.count) {
                    ShellOutputOpener.open(shellOutputs)
                }
                .layoutPriority(2)
            }
            if showsTrailing {
                Button(action: action) {
                    HStack(spacing: 6 * scale) {
                        if !isCompact, contextPercent != nil || contextText != nil {
                            GroupedContext(percent: contextPercent, text: contextText)
                        }
                        attention
                    }
                }
                .buttonStyle(.plain)
                .layoutPriority(2)
                .accessibilityHidden(true)
            }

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
        .padding(.vertical, 3 * scale)
        .background(isHovered ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 8 * scale, style: .continuous))
        .onHover { isHovered = $0 }
    }

    private var sessionHeadline: some View {
        HStack(spacing: 6 * scale) {
            Text(session.projectName)
                .font(.system(size: 12 * scale, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
            Text(session.displayState.displayName)
                .font(.system(size: 11 * scale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(0)
        }
    }

    @ViewBuilder private var attention: some View {
        if session.needsAction {
            AttentionDot(color: session.state == .failed ? .red : .orange,
                         isBlinking: !session.isAcknowledged)
        } else if session.state == .completed {
            AttentionDot(color: .green, isBlinking: false)
        }
    }

    private var showsTrailing: Bool {
        attentionIsVisible || (!isCompact && (contextPercent != nil || contextText != nil))
    }

    private var attentionIsVisible: Bool {
        session.needsAction || session.state == .completed
    }

    private func accessibilityLabel(shellCount: Int) -> String {
        var parts = [session.projectName, session.id.providerID.displayName, session.displayState.displayName]
        if let model { parts.append(model) }
        if let contextPercent {
            parts.append(ContextRing.tip(for: contextPercent))
        } else if let contextText {
            parts.append(contextText)
        }
        if session.backgroundTaskCount > 0 {
            parts.append(BackgroundTaskBadge.tip(for: session))
        }
        if shellCount > 0 {
            parts.append(ShellTaskButton.tip(count: shellCount))
        }
        return parts.joined(separator: ", ")
    }
}

/// A background shell Claude is still running. The click follows its output in Terminal.
private struct ShellTaskButton: View {
    let count: Int
    let action: () -> Void

    @Environment(\.widgetScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func tip(count: Int) -> String {
        count == 1 ? "1 shell" : "\(count) shells"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "terminal")
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse, options: .repeating.speed(0.55), isActive: !reduceMotion)
                .frame(width: 18 * scale, height: 18 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(HoverTip(text: Self.tip(count: count)))
        .accessibilityLabel(Self.tip(count: count))
        .accessibilityHint("Opens the shell output in Terminal")
    }
}

/// A count of background skills still running. The words are on the tooltip, so the title keeps the line.
private struct BackgroundTaskBadge: View {
    let count: Int
    let tooltip: String

    @Environment(\.widgetScale) private var scale

    static func tip(for session: AgentSession) -> String {
        let tasks = session.backgroundAgentIDs.count
        let forks = session.busyBackgroundSessionCount
        var parts = ["Working in background"]
        if tasks > 0 {
            let detail = tasks == 1 ? "1 background subagent" : "\(tasks) background subagents"
            if session.mainTurnFinished {
                parts.append("Waiting for \(detail)")
            } else {
                parts.append(detail)
            }
        }
        if forks > 0 {
            parts.append(forks == 1 ? "1 background session" : "\(forks) background sessions")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10 * scale, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5 * scale)
            .padding(.vertical, 1 * scale)
            .frame(minWidth: 16 * scale)
            .background(Color.primary.opacity(0.12), in: Capsule())
            .modifier(HoverTip(text: tooltip))
            .accessibilityLabel(tooltip)
    }
}

/// A token count has no ring. A window percentage is only the ring; the words appear on hover.
private struct GroupedContext: View {
    let percent: Double?
    let text: String?

    @Environment(\.widgetScale) private var scale

    var body: some View {
        if let percent {
            ContextRing(percent: percent)
        } else if let text {
            Text(text)
                .font(.system(size: 11 * scale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .help("Tokens in this agent's context")
        }
    }
}

/// A thin ring filled clockwise from the top. Hovering it shows the context percentage.
private struct ContextRing: View {
    /// 0...100.
    let percent: Double

    @Environment(\.widgetScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func tip(for percent: Double) -> String {
        "\(Int(percent.rounded()))% context"
    }

    var body: some View {
        let fraction = min(1, max(0, percent / 100))
        let line = 1.4 * scale
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.22), lineWidth: line)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Color.primary, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 12 * scale, height: 12 * scale)
        .frame(width: 18 * scale, height: 18 * scale)
        .contentShape(Rectangle())
        .modifier(HoverTip(text: Self.tip(for: percent)))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: fraction)
        .accessibilityLabel(Self.tip(for: percent))
    }
}

/// The floating label used by the context ring and the background-task badge.
private struct HoverTip: ViewModifier {
    let text: String

    @Environment(\.widgetScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsTip = false
    @State private var hoverTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .background(HoverProbe { hovering in
                hoverTask?.cancel()
                if hovering {
                    hoverTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        showsTip = true
                    }
                } else {
                    showsTip = false
                }
            })
            .overlay(alignment: .topTrailing) {
                if showsTip {
                    Text(text)
                        .font(.system(size: 11 * scale))
                        .padding(.horizontal, 8 * scale)
                        .padding(.vertical, 4 * scale)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6 * scale, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
                                .strokeBorder(.white.opacity(0.16))
                        }
                        .shadow(color: .black.opacity(0.28), radius: 6 * scale, y: 2 * scale)
                        .fixedSize()
                        .offset(y: -24 * scale)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showsTip)
            .zIndex(showsTip ? 1 : 0)
            .onDisappear { hoverTask?.cancel() }
    }
}

/// Hover tracking that still fires while the floating panel is not the active app.
private struct HoverProbe: NSViewRepresentable {
    var onHover: (Bool) -> Void

    func makeNSView(context: Context) -> HoverProbeView {
        let view = HoverProbeView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: HoverProbeView, context: Context) {
        view.onHover = onHover
    }
}

private final class HoverProbeView: NSView {
    var onHover: (Bool) -> Void = { _ in }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    /// Clicks pass through to the session row. The tracking area still sees the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}
