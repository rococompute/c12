import SwiftUI
import AppKit
import Bonsplit

// The mailbox (C11-397) without the surface title bar: the envelope sits among
// the pane's tab controls (bonsplit's `paneControlsAccessory`, right of the
// globe) for the pane's selected panel, and its drawer hangs
// under the tab bar from an anchor at the top of that panel. The two halves
// meet in the panel's `MailboxDrawerController`.

/// One panel's mailbox drawer: its presenter, size and open state, shared by
/// the envelope that toggles it and the anchor it hangs from.
@MainActor
final class MailboxDrawerController: ObservableObject {
    private static var controllers: [UUID: MailboxDrawerController] = [:]

    static func forPanel(_ panelId: UUID) -> MailboxDrawerController {
        if let controller = controllers[panelId] { return controller }
        let controller = MailboxDrawerController(panelId: panelId)
        controllers[panelId] = controller
        return controller
    }

    /// A closed panel's drawer goes with it (MailboxBadgeStore.forget).
    static func discard(_ panelId: UUID) {
        controllers.removeValue(forKey: panelId)?.close(animated: false)
    }

    let panelId: UUID
    let presenter = CollapsedSheetPresenter()
    let geometry = MailboxDrawerGeometry()
    @Published private(set) var isOpen = false
    /// The panel's width, from the anchor; an open drawer follows it.
    var width: CGFloat = 0 {
        didSet { if isOpen, abs(oldValue - width) > 0.5 { updateGeometry() } }
    }

    private init(panelId: UUID) { self.panelId = panelId }

    func toggle(workspace: Workspace, style: MailboxDrawerStyle) {
        if isOpen { close(animated: true) } else { present(workspace: workspace, style: style) }
    }

    func close(animated: Bool) {
        guard isOpen || presenter.isPresented else { return }
        isOpen = false
        presenter.onDismiss = nil
        if animated { presenter.dismissAnimated() } else { presenter.dismiss() }
    }

    /// The drawer is its panel's width (320 pt minimum) and at most 70% of
    /// the window's height.
    private func updateGeometry() {
        let window = presenter.anchorView?.window
        let windowHeight = window?.contentLayoutRect.height ?? 800
        let screenWidth = window?.screen?.visibleFrame.width ?? 4000
        geometry.update(
            width: min(max(width, 320), screenWidth),
            maxHeight: max(220, windowHeight * 0.7)
        )
    }

    private func present(workspace: Workspace, style: MailboxDrawerStyle) {
        guard presenter.anchorView != nil else { return }
        let panelId = panelId
        let state = workspace.panelTitleBarState(panelId: panelId)
        let model = MailboxBadgeStore.shared.model(workspace: workspace, panelId: panelId)
        updateGeometry()
        let workspaceId = workspace.id
        let drawer = MailboxDrawerView(
            model: model,
            panelTitle: state.title,
            panelNumber: TerminalController.shared.surfaceOrdinal(forSurfaceUUID: panelId),
            mailboxAddress: state.mailboxAddress,
            inboxURL: MailboxBadgeStore.shared.inboxURL(workspaceId: workspaceId, panelId: panelId),
            geometry: geometry,
            style: style,
            resolveSenders: { names in PanelTitleBarView.resolveSenders(names, preferring: workspaceId) },
            onClose: { [weak self] in
                // Same path as a second click on the envelope.
                self?.close(animated: true)
            },
            resolvePanels: { ids in PanelTitleBarView.resolvePanels(ids) },
            onOpenGlobalView: { [weak self, weak workspace] in
                self?.close(animated: true)
                guard let workspace else { return }
                MessagesPageWeb.open(centredOn: panelId, in: workspace)
            }
        )
        presenter.onDismiss = { [weak self] in self?.isOpen = false }
        // Opening is a reason to recount: a hand-dropped file would otherwise
        // wait for the reconcile while the drawer already lists it.
        MailboxBadgeStore.inboxChanged(workspaceId: workspaceId, panelId: panelId)
        isOpen = true
        presenter.present(rootView: AnyView(drawer))
        if !presenter.isPresented { isOpen = false }
    }
}

/// The drawer's colours: the theme's title-bar roles, as the surface title
/// bar used them.
@MainActor
struct MailboxDrawerTheme {
    static func style(
        themeManager: ThemeManager,
        colorScheme: ColorScheme,
        migrated: Bool,
        scale: CGFloat
    ) -> MailboxDrawerStyle {
        let context = themeManager.makeContext(colorScheme: colorScheme)
        let themed = migrated && themeManager.isEnabled
        func color(_ role: ThemeRole) -> NSColor? {
            themed ? themeManager.resolve(role, context: context) : nil
        }
        let background: NSColor = color(.titleBar_background) ?? .windowBackgroundColor
        return MailboxDrawerStyle(
            background: background.withAlphaComponent(1),
            foreground: color(.titleBar_foreground).map { Color(nsColor: $0) } ?? .primary,
            secondary: color(.titleBar_foregroundSecondary).map { Color(nsColor: $0) } ?? .secondary,
            border: Color(nsColor: color(.titleBar_borderBottom) ?? .separatorColor),
            scale: scale
        )
    }
}

/// The envelope among a pane's tab controls, for the pane's selected panel,
/// in the same icon colour as the terminal and globe buttons. While mail
/// waits it shows the unread count, and the envelope fills only while its
/// pane is focused (outlined otherwise, as an empty inbox is). Highlighted
/// while the drawer is open. A panel that shows no mailbox draws nothing.
struct PaneMailboxButton: View {
    let workspace: Workspace
    let paneId: PaneID
    let panelId: UUID
    let appearance: BonsplitConfiguration.Appearance

    var body: some View {
        if PanelTitleBarState.showsMailbox(
            panelType: workspace.panels[panelId]?.panelType,
            hasMail: MailboxBadgeStore.shared.summary(workspace: workspace, panelId: panelId).hasMail
        ) {
            PaneMailboxButtonBody(
                workspace: workspace,
                panelId: panelId,
                model: MailboxBadgeStore.shared.model(workspace: workspace, panelId: panelId),
                drawer: MailboxDrawerController.forPanel(panelId),
                appearance: appearance,
                // Read here so focus changes re-evaluate this view.
                isPaneFocused: workspace.bonsplitController.focusedPaneId == paneId
            )
            .id(panelId)
        }
    }
}

private struct PaneMailboxButtonBody: View {
    let workspace: Workspace
    let panelId: UUID
    @ObservedObject var model: MailboxBadgeModel
    @ObservedObject var drawer: MailboxDrawerController
    let appearance: BonsplitConfiguration.Appearance
    let isPaneFocused: Bool

    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chromeScaleTokens) private var chromeTokens
    @AppStorage(ThemeAppStorage.Keys.m1bSurfaceTitleBarMigrated, store: ThemeAppStorage.defaults)
    private var m1bSurfaceTitleBarMigrated = false

    private var unread: Int { model.summary.unread }

    var body: some View {
        SplitToolbarButton(
            systemImage: unread > 0 && isPaneFocused ? "envelope.fill" : "envelope",
            tooltip: helpText,
            appearance: appearance,
            badge: unread > 0 ? MailboxPanelMail.countText(unread) : nil,
            isActive: drawer.isOpen
        ) {
            drawer.toggle(
                workspace: workspace,
                style: MailboxDrawerTheme.style(
                    themeManager: themeManager,
                    colorScheme: colorScheme,
                    migrated: m1bSurfaceTitleBarMigrated,
                    scale: chromeTokens.surfaceTitleBarTitle / 12
                )
            )
        }
        // A mouse-down on the envelope is its own toggle, not a click outside.
        .background(CollapsedSheetTrailingAnchorReader { drawer.presenter.trailingAnchorView = $0 })
        .accessibilityLabel(Text(MailboxHoldCopy.cellAccessibility(
            unread: unread,
            received: model.summary.received,
            heldBehindDraft: model.heldBehindDraft
        )))
        // The badge store reconciles counts faster for cells on screen.
        .onAppear { MailboxBadgeStore.shared.cellAppeared(panelId: panelId) }
        .onDisappear { MailboxBadgeStore.shared.cellDisappeared(panelId: panelId) }
    }

    private var helpText: String {
        var lines: [String] = []
        if unread > 0 {
            var line = String(
                localized: "mailbox.cell.help.unread",
                defaultValue: "\(unread) unread: the agent has not taken them yet"
            )
            if let oldest = model.summary.oldestUnreadAt {
                line += " " + String(
                    localized: "mailbox.cell.help.oldest",
                    defaultValue: "(oldest \(MailboxDrawerText.age(of: oldest, now: Date())))"
                )
            }
            lines.append(line)
        }
        lines.append(String(localized: "mailbox.cell.help.received", defaultValue: "\(model.summary.received) received"))
        lines = MailboxHoldCopy.cellHelp(linesBeforeHold: lines, heldBehindDraft: model.heldBehindDraft)
        lines.append(String(localized: "mailbox.cell.help.open", defaultValue: "Click to read"))
        return lines.joined(separator: "\n")
    }
}

/// Where a panel's mailbox drawer hangs: a zero-height strip across the top
/// of the panel, right under the tab bar. It closes the drawer when the panel
/// leaves the screen.
struct MailboxDrawerAnchor: View {
    let panelId: UUID
    let isVisibleInUI: Bool

    var body: some View {
        let drawer = MailboxDrawerController.forPanel(panelId)
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 0)
            .background(CollapsedSheetAnchorReader { drawer.presenter.anchorView = $0 })
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { drawer.width = geometry.size.width }
                        .onChange(of: geometry.size.width) { _, width in drawer.width = width }
                }
            )
            .onChange(of: isVisibleInUI) { _, visible in
                if !visible { drawer.close(animated: false) }
            }
            .onDisappear { drawer.close(animated: false) }
            .accessibilityHidden(true)
    }
}
