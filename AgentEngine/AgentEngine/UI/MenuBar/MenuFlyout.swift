import Combine
import AppKit
import SwiftUI

/// The agent list of one account, shown in its own panel beside the menu bar panel, like a submenu.
/// The panel never becomes key, so the menu bar panel stays open while it is used.
@MainActor
final class MenuFlyout: ObservableObject {
    static let shared = MenuFlyout()

    @Published private(set) var slotID: AccountSlot.ID?

    private static let width: CGFloat = 340
    private static let maxHeight: CGFloat = 420
    private var panel: FlyoutPanel?
    private var contentHeight: CGFloat = 0
    private weak var menuWindow: NSWindow?
    /// Distance from the top of the menu panel to the top of the clicked card.
    private var cardTop: CGFloat = 0

    func toggle(_ slot: AccountSlot, cardTop: CGFloat, store: SessionStore, usage: UsageStore) {
        if slotID == slot.id { hide(); return }
        guard let menu = NSApp.keyWindow else { return }
        menuWindow = menu
        self.cardTop = cardTop
        slotID = slot.id
        let root = FlyoutContent(slot: slot, onHeight: { [weak self] in self?.setHeight($0) }, onClose: { [weak self] in self?.hide() })
            .environmentObject(store)
            .environmentObject(usage)
        let panel = self.panel ?? FlyoutPanel()
        let host = FirstMouseHostingView(rootView: AnyView(root))
        panel.contentView = host
        self.panel = panel
        place()
        panel.orderFront(nil)
    }

    func hide() {
        slotID = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    private func setHeight(_ height: CGFloat) {
        guard height != contentHeight else { return }
        contentHeight = height
        place()
    }

    /// Beside the menu panel (left, or right when there is no room), its top level with the clicked card.
    private func place() {
        guard let panel, let menu = menuWindow else { return }
        let height = min(max(contentHeight, 60), Self.maxHeight)
        let visible = (menu.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var x = menu.frame.minX - 8 - Self.width
        if x < visible.minX { x = menu.frame.maxX + 8 }
        // Level with the clicked card, but never below the bottom of the screen.
        let top = menu.frame.maxY - cardTop
        let y = max(top - height, visible.minY + 8)
        let frame = NSRect(x: x, y: y, width: Self.width, height: height)
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }
}

private final class FlyoutPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct FlyoutContent: View {
    let slot: AccountSlot
    let onHeight: (CGFloat) -> Void
    let onClose: () -> Void

    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var usage: UsageStore
    private let focusService = SessionFocusService()

    var body: some View {
        let sessions = slot.sessions(in: store.sortedSessions, usage: usage)
        ScrollView {
            SessionListView(
                sessions: sessions,
                now: .now,
                onSelect: { session in
                    focusService.focus(session)
                    store.acknowledge(session.id)
                    onClose()
                },
                onMarkHandled: { store.markHandled($0) },
                onRemove: { store.remove($0) }
            )
            .padding(6)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { onHeight($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12)) }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: sessions.isEmpty) { _, empty in if empty { onClose() } }
    }
}
