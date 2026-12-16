import AppKit
import Bonsplit
import Combine
import SwiftUI

final class NonDraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
}

enum TitlebarControlsStyle: Int, CaseIterable, Identifiable {
    case classic
    case compact
    case roomy
    case pillGroup
    case softButtons

    var id: Int { rawValue }

    var menuTitle: String {
        switch self {
        case .classic:
            return "Classic"
        case .compact:
            return "Compact"
        case .roomy:
            return "Roomy"
        case .pillGroup:
            return "Pill Group"
        case .softButtons:
            return "Soft Buttons"
        }
    }

    var config: TitlebarControlsStyleConfig {
        switch self {
        case .classic:
            return TitlebarControlsStyleConfig(
                spacing: 10,
                iconSize: TitlebarControlsStyleConfig.sidebarIconSize,
                buttonSize: 24,
                badgeSize: 14,
                badgeOffset: CGSize(width: 2, height: -2),
                groupPadding: TitlebarControlsStyleConfig.backdropInsets,
                buttonBackground: false,
                buttonCornerRadius: 8,
                hoverBackground: false
            )
        case .compact:
            return TitlebarControlsStyleConfig(
                spacing: 6,
                iconSize: TitlebarControlsStyleConfig.sidebarIconSize,
                buttonSize: 20,
                badgeSize: 12,
                badgeOffset: CGSize(width: 1, height: -1),
                groupPadding: TitlebarControlsStyleConfig.backdropInsets,
                buttonBackground: false,
                buttonCornerRadius: 6,
                hoverBackground: false
            )
        case .roomy:
            return TitlebarControlsStyleConfig(
                spacing: 14,
                iconSize: TitlebarControlsStyleConfig.sidebarIconSize,
                buttonSize: 28,
                badgeSize: 16,
                badgeOffset: CGSize(width: 3, height: -3),
                groupPadding: TitlebarControlsStyleConfig.backdropInsets,
                buttonBackground: false,
                buttonCornerRadius: 10,
                hoverBackground: false
            )
        case .pillGroup:
            return TitlebarControlsStyleConfig(
                spacing: 8,
                iconSize: TitlebarControlsStyleConfig.sidebarIconSize,
                buttonSize: 24,
                badgeSize: 14,
                badgeOffset: CGSize(width: 2, height: -2),
                groupPadding: TitlebarControlsStyleConfig.backdropInsets,
                buttonBackground: false,
                buttonCornerRadius: 8,
                hoverBackground: true
            )
        case .softButtons:
            return TitlebarControlsStyleConfig(
                spacing: 8,
                iconSize: TitlebarControlsStyleConfig.sidebarIconSize,
                buttonSize: 26,
                badgeSize: 14,
                badgeOffset: CGSize(width: 2, height: -2),
                groupPadding: TitlebarControlsStyleConfig.backdropInsets,
                buttonBackground: true,
                buttonCornerRadius: 8,
                hoverBackground: false
            )
        }
    }
}

struct TitlebarControlsStyleConfig {
    let spacing: CGFloat
    let iconSize: CGFloat
    let buttonSize: CGFloat
    let badgeSize: CGFloat
    let badgeOffset: CGSize
    /// Includes the backdrop inset, so every reserve derived from it covers the backdrop.
    let groupPadding: EdgeInsets
    let buttonBackground: Bool
    let buttonCornerRadius: CGFloat
    let hoverBackground: Bool

    static let trafficLightInset: CGFloat = 78
    /// Shared by the sidebar's top controls and footer info/bell buttons.
    static let sidebarIconSize: CGFloat = 12
    static let leadingPadding: CGFloat = 4
    static let sidebarInset: CGFloat = WorkspacePaneSpacing.gap
    /// The controls already include leadingPadding; sidebar hosts add only
    /// the remainder so their backdrop aligns with the Toggle View button.
    static let sidebarHostLeadingPadding = sidebarInset - leadingPadding
    /// Sidebar toggle, Back, Forward. c12: New Group and New Workspace join
    /// them after Forward at two or more sidebar columns.
    static let controlCount = 3
    static let wideControlCount = 5

    static func controlCount(wide: Bool) -> Int { wide ? wideControlCount : controlCount }
    /// Space between the controls and the edge of their solid backdrop.
    static let backdropInsets = EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
    static let hintRightSafetyShift: CGFloat = 10

    func titlebarRowWidth(wide: Bool = false) -> CGFloat {
        let count = CGFloat(Self.controlCount(wide: wide))
        return count * buttonSize
            + (count - 1) * spacing
            + groupPadding.leading + groupPadding.trailing
    }

    func titleLeadingPadding(sidebarWidth: CGFloat, sidebarVisible: Bool,
                             isFullScreen: Bool, wideControls: Bool = false, extra: CGFloat = 0,
                             hintXOffset: Double = ShortcutHintDebugSettings.defaultTitlebarHintX) -> CGFloat {
        if isFullScreen { return sidebarVisible ? 12 : 8 }
        // AppKit places the left accessory after the traffic lights. Use the
        // same fixed button geometry as the accessory on the very first frame;
        // measuring an unattached NSView can otherwise report a zero width.
        let trailingInset = Self.hintTrailingInset(xOffset: hintXOffset)
        let contentOrigin = sidebarVisible ? sidebarWidth : 0
        return max(12, Self.trafficLightInset + Self.leadingPadding + titlebarRowWidth(wide: wideControls)
                   + trailingInset - contentOrigin + extra)
    }

    /// Every control sits on the opaque backdrop, whose fill is derived from the
    /// titlebar background, so the titlebar foreground contrasts with it.
    /// Filled button styles keep their own control-background color.
    func controlForeground(customTitlebarForeground: Color) -> Color {
        buttonBackground ? .primary : customTitlebarForeground
    }

    var backdropCornerRadius: CGFloat {
        buttonCornerRadius + Self.backdropInsets.top
    }

    static func hintTrailingInset(xOffset: Double) -> CGFloat {
        // The entire padded accessory is hit-testable, including hint shadow space.
        CGFloat(max(0, ShortcutHintDebugSettings.clamped(xOffset))) + hintRightSafetyShift + 8
    }

    /// The wrapped (minimal mode) group: three buttons to a row.
    func sidebarRowsHeight(wide: Bool = false) -> CGFloat {
        // Wide sidebars now share one full-width controls row with the view toggle.
        buttonSize + groupPadding.top + groupPadding.bottom
    }

    var sidebarRowSpacing: CGFloat {
        (136 - groupPadding.leading - groupPadding.trailing - 3 * buttonSize) / 2
    }
}

/// Title text and control-group colors, both derived from the titlebar
/// background (the `chrome.titleBar.background` token when themes drive it).
/// The backdrop is opaque and moved toward the foreground, so it reads as a
/// distinct solid group in light and dark titlebars and the icons keep contrast.
struct TitlebarControlsColors: Equatable {
    static let backdropFraction: CGFloat = 0.14

    let foreground: Color
    let backdrop: Color
    let backdropNSColor: NSColor

    init(titlebarBackground: NSColor) {
        let base = (titlebarBackground.usingColorSpace(.sRGB) ?? titlebarBackground).withAlphaComponent(1)
        let light = base.isLightColor
        foreground = light ? Color.black.opacity(0.78) : Color.white.opacity(0.82)
        backdropNSColor = base.blended(withFraction: Self.backdropFraction, of: light ? .black : .white) ?? base
        backdrop = Color(nsColor: backdropNSColor)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.foreground == rhs.foreground && lhs.backdropNSColor == rhs.backdropNSColor
    }
}

final class TitlebarControlsViewModel: ObservableObject {
    weak var notificationsAnchorView: NSView?
}

extension Notification.Name {
    static let cmuxNotificationsPopoverVisibilityDidChange = Notification.Name("cmux.notificationsPopoverVisibilityDidChange")
}

private enum NotificationsPopoverVisibilityUserInfoKey {
    static let isShown = "isShown"
}

private func postNotificationsPopoverVisibilityDidChange(isShown: Bool) {
    NotificationCenter.default.post(
        name: .cmuxNotificationsPopoverVisibilityDidChange,
        object: nil,
        userInfo: [NotificationsPopoverVisibilityUserInfoKey.isShown: isShown]
    )
}

/// c12: the sidebar footer's bell, one per window, which a notifications
/// popover opened without an anchor (shortcut, menu) points at.
@MainActor
enum SidebarNotificationsAnchor {
    private static let views = NSHashTable<NSView>.weakObjects()

    static func register(_ view: NSView) {
        views.add(view)
    }

    static func view(in window: NSWindow?) -> NSView? {
        guard let window else { return nil }
        return views.allObjects.first { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 }
    }
}

struct NotificationsAnchorView: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AnchorNSView()
        view.onLayout = { [weak view] in
            guard let view else { return }
            onResolve(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class AnchorNSView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

struct ShortcutHintLanePlanner {
    static func assignLanes(for intervals: [ClosedRange<CGFloat>], minSpacing: CGFloat = 4) -> [Int] {
        guard !intervals.isEmpty else { return [] }

        var laneMaxX: [CGFloat] = []
        var lanes: [Int] = []
        lanes.reserveCapacity(intervals.count)

        for interval in intervals {
            var lane = 0
            while lane < laneMaxX.count {
                let requiredMinX = laneMaxX[lane] + minSpacing
                if interval.lowerBound >= requiredMinX {
                    break
                }
                lane += 1
            }

            if lane == laneMaxX.count {
                laneMaxX.append(interval.upperBound)
            } else {
                laneMaxX[lane] = max(laneMaxX[lane], interval.upperBound)
            }
            lanes.append(lane)
        }

        return lanes
    }
}

struct ShortcutHintHorizontalPlanner {
    static func assignRightEdges(for intervals: [ClosedRange<CGFloat>], minSpacing: CGFloat = 6) -> [CGFloat] {
        guard !intervals.isEmpty else { return [] }

        var assignedRightEdges = Array(repeating: CGFloat.zero, count: intervals.count)
        var nextMaxRight = CGFloat.greatestFiniteMagnitude

        for index in stride(from: intervals.count - 1, through: 0, by: -1) {
            let interval = intervals[index]
            let width = interval.upperBound - interval.lowerBound
            let preferredRightEdge = interval.upperBound
            let adjustedRightEdge = min(preferredRightEdge, nextMaxRight)
            assignedRightEdges[index] = adjustedRightEdge
            nextMaxRight = adjustedRightEdge - width - minSpacing
        }

        return assignedRightEdges
    }
}

func titlebarShortcutHintHeight(for config: TitlebarControlsStyleConfig) -> CGFloat {
    max(14, config.iconSize + 1)
}

func titlebarShortcutHintVerticalOffset(for config: TitlebarControlsStyleConfig) -> CGFloat {
    max(0, floor(config.buttonSize - titlebarShortcutHintHeight(for: config)))
}

struct TitlebarControlButton<Content: View>: View {
    let config: TitlebarControlsStyleConfig
    var width: CGFloat? = nil
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var isHovering = false

    var body: some View {
        let baseButton = Button(action: action) {
            content()
                .frame(width: width ?? config.buttonSize, height: config.buttonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: width ?? config.buttonSize, height: config.buttonSize)
        .contentShape(Rectangle())
        .background(hoverBackground)

        if titlebarControlsShouldTrackButtonHover(config: config) {
            baseButton.onHover { isHovering = $0 }
        } else {
            baseButton
        }
    }

    @ViewBuilder
    private var hoverBackground: some View {
        if config.hoverBackground && isHovering {
            RoundedRectangle(cornerRadius: config.buttonCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.08))
        }
    }
}

/// Leave primary clicks and hover tracking to the SwiftUI titlebar button.
private struct GraphLabelClickTarget: NSViewRepresentable {
    let toggle: () -> Void

    final class Target: NSView {
        var toggle: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .rightMouseDown else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { toggle?() }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ target: Target, context: Context) { target.toggle = toggle }
}

struct SidebarTitlebarControlRowLayout {
    let width: CGFloat
    let spacing: CGFloat

    init(config: TitlebarControlsStyleConfig, sidebarWidth: CGFloat,
         nativeAccessory: Bool, toggleWidth: CGFloat) {
        let hostOrigin = nativeAccessory ? TitlebarControlsStyleConfig.trafficLightInset
            : TitlebarControlsStyleConfig.sidebarHostLeadingPadding
        let available = sidebarWidth - hostOrigin - TitlebarControlsStyleConfig.leadingPadding
            - config.groupPadding.leading
            - TitlebarControlsStyleConfig.sidebarInset
        // At exceptionally small chrome scales the existing native controls
        // can overhang the sidebar. Keep all actions distinct and clickable.
        let count = CGFloat(TitlebarControlsStyleConfig.wideControlCount)
        width = max(available, count * config.buttonSize + 8 + toggleWidth)
        spacing = min(config.spacing, max(0, (width - count * config.buttonSize - 8 - toggleWidth) / (count - 1)))
    }
}

/// Flexible space keeps the view action at the sidebar edge; compact spacing
/// prevents overlap beside traffic lights, including with larger button styles.
struct SidebarTitlebarControlRow<Controls: View, Toggle: View>: View {
    let config: TitlebarControlsStyleConfig
    let sidebarWidth: CGFloat
    let nativeAccessory: Bool
    let toggleWidth: CGFloat
    @ViewBuilder let controls: () -> Controls
    @ViewBuilder let toggle: () -> Toggle

    var body: some View {
        let layout = SidebarTitlebarControlRowLayout(config: config, sidebarWidth: sidebarWidth,
            nativeAccessory: nativeAccessory, toggleWidth: toggleWidth)
        HStack(spacing: 0) {
            HStack(spacing: layout.spacing) { controls() }
            Spacer(minLength: 8)
                .overlay { WindowDragHandleView() }
            toggle().frame(width: toggleWidth)
        }
        .frame(width: layout.width)
    }
}

struct TitlebarControlsView: View {
    @ObservedObject private var history = FocusHistoryStore.shared
    @ObservedObject var notificationStore: TerminalNotificationStore
    @ObservedObject var viewModel: TitlebarControlsViewModel
    @ObservedObject var sidebarState: SidebarState
    let onToggleNotifications: () -> Void
    let onNewTab: () -> Void
    let visibilityMode: TitlebarControlsVisibilityMode
    var wrapsRows = false
    var nativeAccessory = false
    @AppStorage("titlebarControlsStyle") private var styleRawValue = TitlebarControlsStyle.classic.rawValue
    @AppStorage(SidebarGraphSettings.showGraphKey) private var showsSidebarGraph = false
    @AppStorage(SidebarGraphSettings.showLabelsKey) private var showsGraphLabels = true
    @AppStorage(ShortcutHintDebugSettings.titlebarHintXKey) private var titlebarShortcutHintXOffset = ShortcutHintDebugSettings.defaultTitlebarHintX
    @AppStorage(ShortcutHintDebugSettings.titlebarHintYKey) private var titlebarShortcutHintYOffset = ShortcutHintDebugSettings.defaultTitlebarHintY
    @AppStorage(ShortcutHintDebugSettings.alwaysShowHintsKey) private var alwaysShowShortcutHints = ShortcutHintDebugSettings.defaultAlwaysShowHints
    @State private var shortcutRefreshTick = 0
    /// c12: New Group's name editor, while the title bar holds New Group.
    @State private var showingNewGroup = false
    @State private var newGroupFocusTarget: WorkspaceGroupEditorFocusTarget?
    @State private var isHoveringControls = false
    @State private var isNotificationsPopoverShown = false
    @StateObject private var modifierKeyMonitor = TitlebarShortcutHintModifierMonitor()
    private let titlebarHintBaseXShift: CGFloat = -10

    /// The title bar's buttons in order; a slot's raw value is its position.
    private enum HintSlot: Int, CaseIterable {
        case toggleSidebar
        case historyBack
        case historyForward
        /// c12: only at two or more columns (`showsGroupControls`).
        case newGroup
        case newWorkspace

        var isGroupControl: Bool { self == .newGroup || self == .newWorkspace }

        /// The shortcut a slot's hint shows.
        var action: KeyboardShortcutSettings.Action? {
            switch self {
            case .toggleSidebar:
                return .toggleSidebar
            case .historyBack:
                return .focusHistoryBack
            case .historyForward:
                return .focusHistoryForward
            case .newGroup:
                return nil
            case .newWorkspace:
                return .newWorkspace
            }
        }
    }

    private struct TitlebarHintLayoutItem: Identifiable {
        let action: KeyboardShortcutSettings.Action
        let shortcut: StoredShortcut
        let width: CGFloat
        let leftEdge: CGFloat
        let topOffset: CGFloat

        var id: String { action.rawValue }
    }

    /// c12: New Group and New Workspace follow Forward, and the row spans the
    /// sidebar ending with the view toggle, only at two or more columns. The
    /// one-column sidebar has neither (and no graph view).
    private var showsGroupControls: Bool {
        sidebarState.isVisible && sidebarState.showsWideControls
    }

    private var shouldShowTitlebarShortcutHints: Bool {
        alwaysShowShortcutHints || modifierKeyMonitor.isModifierPressed
    }

    private var shouldShowControls: Bool {
        if visibilityMode == .alwaysVisible {
            return true
        }
        return isHoveringControls || isNotificationsPopoverShown || shouldShowTitlebarShortcutHints
    }

    var body: some View {
        // Force the `.safeHelp(...)` tooltips to re-evaluate when shortcuts are changed in settings.
        // (The titlebar controls don't otherwise re-render on UserDefaults changes.)
        let _ = shortcutRefreshTick
        let style = TitlebarControlsStyle(rawValue: styleRawValue) ?? .classic
        let config = style.config
        controlsGroup(config: config)
            .padding(.leading, TitlebarControlsStyleConfig.leadingPadding)
            .padding(.trailing, titlebarHintTrailingInset)
            .contentShape(Rectangle())
            .opacity(shouldShowControls ? 1 : 0)
            .allowsHitTesting(shouldShowControls)
            .animation(.easeInOut(duration: 0.14), value: shouldShowControls)
            .background(
                WindowAccessor { window in
                    modifierKeyMonitor.setHostWindow(window)
                }
                .frame(width: 0, height: 0)
            )
            .onHover { hovering in
                isHoveringControls = hovering
            }
            .onReceive(NotificationCenter.default.publisher(for: KeyboardShortcutSettings.didChangeNotification)) { _ in
                shortcutRefreshTick &+= 1
            }
            .onAppear {
                isNotificationsPopoverShown = AppDelegate.shared?.isNotificationsPopoverShown() ?? false
            }
            .onReceive(NotificationCenter.default.publisher(for: .cmuxNotificationsPopoverVisibilityDidChange)) { notification in
                isNotificationsPopoverShown = (notification.userInfo?[NotificationsPopoverVisibilityUserInfoKey.isShown] as? Bool) ?? false
            }
            .onAppear {
                modifierKeyMonitor.start()
            }
            .onDisappear {
                modifierKeyMonitor.stop()
            }
    }

    private var titlebarHintTrailingInset: CGFloat {
        // Keep room for blur + shadow so the rightmost hint never clips.
        TitlebarControlsStyleConfig.hintTrailingInset(xOffset: titlebarShortcutHintXOffset)
    }

    private func titlebarHintVerticalBaseOffset(for config: TitlebarControlsStyleConfig) -> CGFloat {
        titlebarShortcutHintVerticalOffset(for: config)
    }

    @ViewBuilder
    private func controlsGroup(config: TitlebarControlsStyleConfig) -> some View {
        let hintLayoutItems = titlebarHintLayoutItems(config: config)
        let buttons = Group {
            TitlebarControlButton(config: config, action: {
                #if DEBUG
                dlog("titlebar.toggleSidebar")
                #endif
                cycleSidebarColumns()
            }) {
                iconLabel(systemName: "sidebar.left", config: config)
            }
            .foregroundStyle(controlForeground(config: config))
            .contextMenu { sidebarColumnsMenu }
            .accessibilityIdentifier("titlebarControl.toggleSidebar")
            .accessibilityLabel(String(localized: "titlebar.sidebar.accessibilityLabel", defaultValue: "Toggle Sidebar"))

            // c12: the notifications bell is in the sidebar footer, right of Help
            // (SidebarNotificationsButton in ContentView.swift).

            historyControl(back: true, config: config)
            historyControl(back: false, config: config)

            // c12: New Group and New Workspace sit here at two or three
            // columns. The one-column layout has no New Group or New
            // Workspace button anywhere (the sidebar has no button row).
            if showsGroupControls {
                newGroupControl(config: config)
                TitlebarControlButton(config: config, action: onNewTab) {
                    iconLabel(systemName: "plus", config: config)
                }
                .foregroundStyle(controlForeground(config: config))
                .accessibilityIdentifier("titlebarControl.newTab")
                .accessibilityLabel(String(localized: "titlebar.newWorkspace.accessibilityLabel", defaultValue: "New Workspace"))
                .safeHelp(KeyboardShortcutSettings.Action.newWorkspace.tooltip(
                    String(localized: "titlebar.newWorkspace.accessibilityLabel", defaultValue: "New Workspace")))
            }
        }

        let content = Group {
            if showsGroupControls {
                SidebarTitlebarControlRow(config: config,
                    sidebarWidth: sidebarState.controlRowWidth,
                    nativeAccessory: nativeAccessory,
                    toggleWidth: viewToggleWidth) {
                    buttons
                } toggle: {
                    viewToggleControl(config: config)
                }
            } else if wrapsRows {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(config.buttonSize),
                    spacing: config.sidebarRowSpacing), count: 3),
                    alignment: .leading, spacing: config.spacing) {
                    buttons
                }
                .frame(width: 136 - config.groupPadding.leading - config.groupPadding.trailing)
            } else {
                HStack(spacing: config.spacing) { buttons }
            }
        }

        let paddedContent = content.padding(config.groupPadding)

        // c12: no backdrop behind the group, just the icons. The padding
        // stays so the title and hints keep their places.
        paddedContent
            .overlay(alignment: .topLeading) {
                titlebarShortcutHintOverlay(items: hintLayoutItems, config: config)
            }
    }

    private var viewToggleLabel: String {
        sidebarState.controlColumns == 2
            ? String(localized: "sidebar.toggleView.short", defaultValue: "View")
            : String(localized: "sidebar.toggleView", defaultValue: "Toggle view")
    }

    private var viewToggleWidth: CGFloat {
        ceil((viewToggleLabel as NSString).size(withAttributes: [.font: NSFont.c12(ofSize: 12)]).width)
            + 18 + 6 + 8
    }

    private func viewToggleControl(config: TitlebarControlsStyleConfig) -> some View {
        let accessibilityLabel = showsSidebarGraph
            ? String(localized: "sidebar.toggleView.showList", defaultValue: "Show Workspace List")
            : String(localized: "sidebar.toggleView.showGraph", defaultValue: "Show Workspace Graph")
        return TitlebarControlButton(config: config, width: viewToggleWidth, action: {
            showsSidebarGraph.toggle()
        }) {
            HStack(spacing: 6) {
                Image(c12Symbol: showsSidebarGraph ? "point.3.connected.trianglepath.dotted" : "list.bullet")
                    .frame(width: 18)
                Text(viewToggleLabel).lineLimit(1)
            }
            .font(.c12(size: 12))
            .padding(.horizontal, 4)
        }
        .foregroundStyle(controlForeground(config: config))
        .overlay { GraphLabelClickTarget { showsGraphLabels.toggle() }.accessibilityHidden(true) }
        .accessibilityIdentifier("SidebarToggleView")
        .accessibilityLabel(accessibilityLabel)
        .help(accessibilityLabel)
    }

    private func newGroupControl(config: TitlebarControlsStyleConfig) -> some View {
        TitlebarControlButton(config: config, action: {
            newGroupFocusTarget = WorkspaceGroupEditorFocusTarget.capture()
            showingNewGroup = true
        }) {
            iconLabel(systemName: "folder.badge.plus", config: config)
        }
        .foregroundStyle(controlForeground(config: config))
        .accessibilityIdentifier("titlebarControl.newGroup")
        .accessibilityLabel(String(localized: "titlebar.newGroup.accessibilityLabel", defaultValue: "New Group"))
        .help(String(localized: "workspaceGroup.new", defaultValue: "New Group"))
        .popover(isPresented: $showingNewGroup, arrowEdge: .bottom) {
            WorkspaceGroupNameEditor(
                initialName: "",
                title: String(localized: "workspaceGroup.new", defaultValue: "New Group"),
                submitTitle: String(localized: "workspaceGroup.create", defaultValue: "Create"),
                focusTarget: newGroupFocusTarget,
                onSubmit: { name in
                    // The window whose title bar was clicked is the key one.
                    guard let manager = AppDelegate.shared?.workspaceManager else { return }
                    _ = try manager.createWorkspaceGroup(name: name)
                },
                onDismiss: { showingNewGroup = false }
            )
        }
    }

    private func historyControl(back: Bool, config: TitlebarControlsStyleConfig) -> some View {
        let destination = back ? history.navigationState.back : history.navigationState.forward
        let action: KeyboardShortcutSettings.Action = back ? .focusHistoryBack : .focusHistoryForward
        let label = back ? String(localized: "menu.history.back", defaultValue: "Back")
            : String(localized: "menu.history.forward", defaultValue: "Forward")
        return TitlebarControlButton(config: config, action: { _ = history.navigate(back: back) }) {
            iconLabel(systemName: back ? "arrow.left" : "arrow.right", config: config)
                .opacity(destination == nil ? 0.35 : 1)
        }
        .foregroundStyle(controlForeground(config: config))
        .disabled(destination == nil)
        .accessibilityIdentifier(back ? "titlebarControl.historyBack" : "titlebarControl.historyForward")
        .accessibilityLabel(label)
        .safeHelp(action.tooltip(historyHelp(back: back, destination: destination)))
    }

    private func controlForeground(config: TitlebarControlsStyleConfig) -> Color {
        config.controlForeground(customTitlebarForeground: sidebarState.customTitlebarForeground)
    }

    private func historyHelp(back: Bool, destination: FocusHistoryEntry?) -> String {
        guard let destination,
              let location = AppDelegate.shared?.locateSurface(surfaceId: destination.panelId),
              let workspace = location.workspaceManager.workspaces.first(where: { $0.id == location.workspaceId }),
              let panel = workspace.panels[destination.panelId] else {
            return back ? String(localized: "titlebar.history.noPrevious", defaultValue: "No previous location")
                : String(localized: "titlebar.history.noLater", defaultValue: "No later location")
        }
        let format = back ? String(localized: "titlebar.history.backDestination", defaultValue: "Back to %@ · %@")
            : String(localized: "titlebar.history.forwardDestination", defaultValue: "Forward to %@ · %@")
        return String(format: format, workspace.panelTitle(panelId: panel.id) ?? panel.displayTitle, workspace.title)
    }

    private func titlebarHintLayoutItems(config: TitlebarControlsStyleConfig) -> [TitlebarHintLayoutItem] {
        let xOffset = CGFloat(ShortcutHintDebugSettings.clamped(titlebarShortcutHintXOffset))
        let intervals = titlebarHintIntervals(config: config, xOffset: xOffset)
        guard !intervals.isEmpty else { return [] }

        // Keep all titlebar hints on the same Y lane and resolve overlaps by shifting left.
        let minimumSpacing: CGFloat = 6
        var items: [TitlebarHintLayoutItem] = []
        items.reserveCapacity(intervals.count)
        for row in 0..<(wrapsRows && !showsGroupControls ? 2 : 1) {
            let rowItems = intervals.filter { $0.row == row }
            let assignedRightEdges = ShortcutHintHorizontalPlanner.assignRightEdges(
                for: rowItems.map { $0.interval }, minSpacing: minimumSpacing)
            for (index, item) in rowItems.enumerated() {
                items.append(
                    TitlebarHintLayoutItem(
                        action: item.action,
                        shortcut: item.shortcut,
                        width: item.width,
                        leftEdge: assignedRightEdges[index] - item.width,
                        topOffset: CGFloat(row) * (config.buttonSize + config.spacing)
                    )
                )
            }
        }
        return items
    }

    private func titlebarHintIntervals(
        config: TitlebarControlsStyleConfig,
        xOffset: CGFloat
    ) -> [(action: KeyboardShortcutSettings.Action, shortcut: StoredShortcut, width: CGFloat, interval: ClosedRange<CGFloat>, row: Int)] {
        guard shouldShowTitlebarShortcutHints else { return [] }

        return HintSlot.allCases.compactMap { slot in
            guard !slot.isGroupControl || showsGroupControls else { return nil }
            guard let action = slot.action else { return nil }
            let shortcut = KeyboardShortcutSettings.shortcut(for: action)
            guard shortcut.command else { return nil }

            let width = titlebarHintWidth(for: shortcut, config: config)
            let rightEdge = config.groupPadding.leading
                + titlebarButtonRightEdge(for: slot, config: config)
                + xOffset
                + TitlebarControlsStyleConfig.hintRightSafetyShift
                + titlebarHintBaseXShift
            let index = slot.rawValue
            return (action, shortcut, width, (rightEdge - width)...rightEdge, wrapsRows && !showsGroupControls ? index / 3 : 0)
        }
    }

    private func titlebarHintWidth(for shortcut: StoredShortcut, config: TitlebarControlsStyleConfig) -> CGFloat {
        let font = NSFont.c12(ofSize: max(8, config.iconSize - 4), weight: .semibold)
        let textWidth = (shortcut.displayString as NSString).size(withAttributes: [.font: font]).width
        return ceil(textWidth) + 12
    }

    private func titlebarButtonRightEdge(for slot: HintSlot, config: TitlebarControlsStyleConfig) -> CGFloat {
        let buttonIndex = slot.rawValue
        let wrapped = wrapsRows && !showsGroupControls
        let index = CGFloat(wrapped ? buttonIndex % 3 : buttonIndex)
        let spacing = showsGroupControls
            ? SidebarTitlebarControlRowLayout(config: config, sidebarWidth: sidebarState.controlRowWidth,
                nativeAccessory: nativeAccessory, toggleWidth: viewToggleWidth).spacing
            : (wrapped ? config.sidebarRowSpacing : config.spacing)
        return (index + 1) * config.buttonSize + index * spacing
    }

    @ViewBuilder
    private func titlebarShortcutHintOverlay(
        items: [TitlebarHintLayoutItem],
        config: TitlebarControlsStyleConfig
    ) -> some View {
        let yOffset = config.groupPadding.top
            + titlebarHintVerticalBaseOffset(for: config)
            + ShortcutHintDebugSettings.clamped(titlebarShortcutHintYOffset)

        ZStack(alignment: .topLeading) {
            ForEach(items) { item in
                titlebarShortcutHintPill(shortcut: item.shortcut, config: config)
                    .accessibilityIdentifier("titlebarShortcutHint.\(item.action.rawValue)")
                    .frame(width: item.width, alignment: .leading)
                    .offset(x: item.leftEdge, y: yOffset + item.topOffset)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: shouldShowTitlebarShortcutHints)
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    private func titlebarShortcutHintPill(
        shortcut: StoredShortcut,
        config: TitlebarControlsStyleConfig
    ) -> some View {
        Text(shortcut.displayString)
            .font(.c12(size: max(8, config.iconSize - 5), weight: .semibold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(minHeight: titlebarShortcutHintHeight(for: config))
            .background(ShortcutHintPillBackground())
    }

    private var sidebarColumnScale: Double {
        Double(ChromeScaleTokens.resolved().multiplier)
    }

    private var sidebarWindowWidth: Double {
        AppDelegate.shared?.sidebarWindowContentWidth(for: sidebarState) ?? 0
    }

    /// Click: hidden → 1 → 2 → 3 columns → hidden, skipping what the window can't fit.
    private func cycleSidebarColumns() {
        sidebarState.cycleColumns(windowWidth: sidebarWindowWidth, scale: sidebarColumnScale)
    }

    /// Right-click: pick a column count directly. A count the window can't
    /// fit falls back to the most that fit.
    @ViewBuilder
    private var sidebarColumnsMenu: some View {
        let shown = sidebarState.shownColumns(windowWidth: sidebarWindowWidth, scale: sidebarColumnScale)
        let choices: [(Int, String)] = [
            (0, String(localized: "sidebar.columns.hide", defaultValue: "Hide Sidebar")),
            (1, String(localized: "sidebar.columns.one", defaultValue: "1 Column")),
            (2, String(localized: "sidebar.columns.two", defaultValue: "2 Columns")),
            (3, String(localized: "sidebar.columns.three", defaultValue: "3 Columns")),
        ]
        ForEach(choices, id: \.0) { count, title in
            // A menu Toggle renders as a native checkmark item.
            Toggle(title, isOn: Binding(
                get: { count == shown },
                set: { _ in
                    #if DEBUG
                    dlog("titlebar.sidebarColumns count=\(count)")
                    #endif
                    sidebarState.show(columns: count, windowWidth: sidebarWindowWidth, scale: sidebarColumnScale)
                }
            ))
        }
    }

    @ViewBuilder
    private func iconLabel(systemName: String, config: TitlebarControlsStyleConfig) -> some View {
        let icon = Image(c12Symbol: systemName)
            .font(.c12Symbol(size: config.iconSize, weight: .semibold))
            .frame(width: config.buttonSize, height: config.buttonSize)

        if config.buttonBackground {
            icon
                .background(
                    RoundedRectangle(cornerRadius: config.buttonCornerRadius)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
                )
        } else {
            icon
        }
    }
}

struct HiddenTitlebarSidebarControlsView: View {
    @ObservedObject var notificationStore: TerminalNotificationStore
    @ObservedObject var sidebarState: SidebarState
    @StateObject private var viewModel = TitlebarControlsViewModel()

    var body: some View {
        TitlebarControlsView(
            notificationStore: notificationStore,
            viewModel: viewModel,
            sidebarState: sidebarState,
            onToggleNotifications: { [viewModel] in
                AppDelegate.shared?.toggleNotificationsPopover(
                    animated: true,
                    anchorView: viewModel.notificationsAnchorView
                )
            },
            onNewTab: {
                if let appDelegate = AppDelegate.shared {
                    appDelegate.presentCreateWorkspaceSheet()
                } else {
                    _ = AppDelegate.shared?.workspaceManager?.addTab()
                }
            },
            visibilityMode: .onHover,
            wrapsRows: true
        )
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityIdentifier("titlebarControl.minimalHost")
    }
}

enum TitlebarControlsVisibilityMode {
    case alwaysVisible
    case onHover
}

@MainActor
private final class TitlebarShortcutHintModifierMonitor: ObservableObject {
    @Published private(set) var isModifierPressed = false

    private weak var hostWindow: NSWindow?
    private var hostWindowDidBecomeKeyObserver: NSObjectProtocol?
    private var hostWindowDidResignKeyObserver: NSObjectProtocol?
    private var flagsMonitor: Any?
    private var keyDownMonitor: Any?
    private var appResignObserver: NSObjectProtocol?
    private var pendingShowWorkItem: DispatchWorkItem?

    func setHostWindow(_ window: NSWindow?) {
        guard hostWindow !== window else { return }
        removeHostWindowObservers()
        hostWindow = window
        guard let window else {
            cancelPendingHintShow(resetVisible: true)
            return
        }

        hostWindowDidBecomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.update(from: NSEvent.modifierFlags, eventWindow: nil)
            }
        }

        hostWindowDidResignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelPendingHintShow(resetVisible: true)
            }
        }

        update(from: NSEvent.modifierFlags, eventWindow: nil)
    }

    func start() {
        guard flagsMonitor == nil else {
            update(from: NSEvent.modifierFlags, eventWindow: nil)
            return
        }

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.update(from: event.modifierFlags, eventWindow: event.window)
            return event
        }

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
            return event
        }

        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelPendingHintShow(resetVisible: true)
            }
        }

        update(from: NSEvent.modifierFlags, eventWindow: nil)
    }

    func stop() {
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
            self.appResignObserver = nil
        }
        removeHostWindowObservers()
        cancelPendingHintShow(resetVisible: true)
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard isCurrentWindow(eventWindow: event.window) else { return }
        cancelPendingHintShow(resetVisible: true)
    }

    private func isCurrentWindow(eventWindow: NSWindow?) -> Bool {
        ShortcutHintModifierPolicy.isCurrentWindow(
            hostWindowNumber: hostWindow?.windowNumber,
            hostWindowIsKey: hostWindow?.isKeyWindow ?? false,
            eventWindowNumber: eventWindow?.windowNumber,
            keyWindowNumber: NSApp.keyWindow?.windowNumber
        )
    }

    private func update(from modifierFlags: NSEvent.ModifierFlags, eventWindow: NSWindow?) {
        guard ShortcutHintModifierPolicy.shouldShowHints(
            for: modifierFlags,
            hostWindowNumber: hostWindow?.windowNumber,
            hostWindowIsKey: hostWindow?.isKeyWindow ?? false,
            eventWindowNumber: eventWindow?.windowNumber,
            keyWindowNumber: NSApp.keyWindow?.windowNumber
        ) else {
            cancelPendingHintShow(resetVisible: true)
            return
        }

        queueHintShow()
    }

    private func queueHintShow() {
        guard !isModifierPressed else { return }
        guard pendingShowWorkItem == nil else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingShowWorkItem = nil
            guard ShortcutHintModifierPolicy.shouldShowHints(
                for: NSEvent.modifierFlags,
                hostWindowNumber: self.hostWindow?.windowNumber,
                hostWindowIsKey: self.hostWindow?.isKeyWindow ?? false,
                eventWindowNumber: nil,
                keyWindowNumber: NSApp.keyWindow?.windowNumber
            ) else { return }
            self.isModifierPressed = true
        }

        pendingShowWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + ShortcutHintModifierPolicy.intentionalHoldDelay, execute: workItem)
    }

    private func cancelPendingHintShow(resetVisible: Bool) {
        pendingShowWorkItem?.cancel()
        pendingShowWorkItem = nil
        if resetVisible {
            isModifierPressed = false
        }
    }

    private func removeHostWindowObservers() {
        if let hostWindowDidBecomeKeyObserver {
            NotificationCenter.default.removeObserver(hostWindowDidBecomeKeyObserver)
            self.hostWindowDidBecomeKeyObserver = nil
        }
        if let hostWindowDidResignKeyObserver {
            NotificationCenter.default.removeObserver(hostWindowDidResignKeyObserver)
            self.hostWindowDidResignKeyObserver = nil
        }
    }
}

struct TitlebarControlsLayoutSnapshot: Equatable {
    let contentSize: NSSize
    let containerHeight: CGFloat
    let yOffset: CGFloat
}

func titlebarControlsShouldTrackButtonHover(config: TitlebarControlsStyleConfig) -> Bool {
    config.hoverBackground
}

func titlebarControlsShouldScheduleForViewSizeChange(
    previous: NSSize,
    current: NSSize,
    tolerance: CGFloat = 0.5
) -> Bool {
    guard current.width > 0, current.height > 0 else { return false }
    guard previous.width > 0, previous.height > 0 else { return true }
    return abs(previous.width - current.width) > tolerance
        || abs(previous.height - current.height) > tolerance
}

func titlebarControlsShouldApplyLayout(
    previous: TitlebarControlsLayoutSnapshot?,
    next: TitlebarControlsLayoutSnapshot,
    tolerance: CGFloat = 0.5
) -> Bool {
    guard let previous else { return true }
    return abs(previous.contentSize.width - next.contentSize.width) > tolerance
        || abs(previous.contentSize.height - next.contentSize.height) > tolerance
        || abs(previous.containerHeight - next.containerHeight) > tolerance
        || abs(previous.yOffset - next.yOffset) > tolerance
}

final class TitlebarControlsAccessoryViewController: NSTitlebarAccessoryViewController, NSPopoverDelegate {
    private let hostingView: NonDraggableHostingView<TitlebarControlsView>
    private let containerView = NSView()
    private let notificationStore: TerminalNotificationStore
    private lazy var notificationsPopover: NSPopover = makeNotificationsPopover()
    private var pendingSizeUpdate = false
    private var fittingSizeNeedsRefresh = true
    private var cachedFittingSize: NSSize?
    private var lastObservedViewSize: NSSize = .zero
    private var lastAppliedLayoutSnapshot: TitlebarControlsLayoutSnapshot?
    private let viewModel = TitlebarControlsViewModel()
    private var userDefaultsObserver: NSObjectProtocol?
    private var feedSubscription: AnyCancellable?
    private var sidebarWidthSubscription: AnyCancellable?
    private var feedClock: Timer?
    private var feedModel: FeedQuickViewModel?
    private let feedKeyboard = FeedQuickViewKeyboardSession()
    private var restoreFeedFocusOnClose = true
    var popoverIsShownForTesting: Bool { notificationsPopover.isShown }
    private var showsWorkspaceTitlebar: Bool { !WorkspacePresentationModeSettings.isMinimal() }

    init(notificationStore: TerminalNotificationStore, sidebarState: SidebarState) {
        self.notificationStore = notificationStore
        let toggleNotifications: () -> Void = { _ = AppDelegate.shared?.toggleNotificationsPopover(animated: true) }
        let newTab = {
            if let appDelegate = AppDelegate.shared {
                appDelegate.presentCreateWorkspaceSheet()
            } else {
                _ = AppDelegate.shared?.workspaceManager?.addTab()
            }
        }

        hostingView = NonDraggableHostingView(
            rootView: TitlebarControlsView(
                notificationStore: notificationStore,
                viewModel: viewModel,
                sidebarState: sidebarState,
                onToggleNotifications: toggleNotifications,
                onNewTab: newTab,
                visibilityMode: .alwaysVisible,
                nativeAccessory: true
            )
        )

        super.init(nibName: nil, bundle: nil)

        view = containerView
        containerView.translatesAutoresizingMaskIntoConstraints = true
        // Prevent the titlebar accessory from clipping button backgrounds
        // at the bottom edge (the system constrains accessory height to the
        // titlebar, which can be slightly shorter than the button frames).
        containerView.wantsLayer = true
        containerView.layer?.masksToBounds = false
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        containerView.addSubview(hostingView)

        userDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyWorkspaceTitlebarVisibility()
            self?.scheduleSizeUpdate(invalidateFittingSize: true)
        }

        // c12: New Group and New Workspace come and go with the sidebar's
        // width, which changes the group's width.
        sidebarWidthSubscription = sidebarState.$controlColumns
            .combineLatest(sidebarState.$isVisible, sidebarState.$controlRowWidth)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleSizeUpdate(invalidateFittingSize: true) }

        applyWorkspaceTitlebarVisibility()
        scheduleSizeUpdate(invalidateFittingSize: true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        feedSubscription?.cancel()
        feedClock?.invalidate()
        feedKeyboard.stop(restoreFocus: false)
        if let userDefaultsObserver {
            NotificationCenter.default.removeObserver(userDefaultsObserver)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        scheduleSizeUpdate(invalidateFittingSize: true)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let currentViewSize = view.bounds.size
        guard titlebarControlsShouldScheduleForViewSizeChange(
            previous: lastObservedViewSize,
            current: currentViewSize
        ) else {
            return
        }
        lastObservedViewSize = currentViewSize
        scheduleSizeUpdate(invalidateFittingSize: true)
    }

    private func scheduleSizeUpdate(invalidateFittingSize: Bool = false) {
        if invalidateFittingSize {
            fittingSizeNeedsRefresh = true
        }
        guard !pendingSizeUpdate else { return }
        pendingSizeUpdate = true
        DispatchQueue.main.async { [weak self] in
            self?.pendingSizeUpdate = false
            self?.updateSize()
        }
    }

    private func updateSize() {
        applyWorkspaceTitlebarVisibility()
        guard showsWorkspaceTitlebar else { return }
        let contentSize: NSSize
        if fittingSizeNeedsRefresh || cachedFittingSize == nil {
            hostingView.invalidateIntrinsicContentSize()
            hostingView.layoutSubtreeIfNeeded()
            cachedFittingSize = hostingView.fittingSize
            fittingSizeNeedsRefresh = false
        }
        contentSize = cachedFittingSize ?? .zero

        guard contentSize.width > 0, contentSize.height > 0 else { return }
        let titlebarHeight = view.window.map { window in
            window.frame.height - window.contentLayoutRect.height
        } ?? contentSize.height
        let containerHeight = max(contentSize.height, titlebarHeight)
        let yOffset = max(0, (containerHeight - contentSize.height) / 2.0)
        let nextLayoutSnapshot = TitlebarControlsLayoutSnapshot(
            contentSize: contentSize,
            containerHeight: containerHeight,
            yOffset: yOffset
        )
        guard titlebarControlsShouldApplyLayout(
            previous: lastAppliedLayoutSnapshot,
            next: nextLayoutSnapshot
        ) else {
            return
        }
        lastAppliedLayoutSnapshot = nextLayoutSnapshot
        preferredContentSize = NSSize(width: contentSize.width, height: containerHeight)
        containerView.frame = NSRect(x: 0, y: 0, width: contentSize.width, height: containerHeight)
        hostingView.frame = NSRect(x: 0, y: yOffset, width: contentSize.width, height: contentSize.height)
    }

    private func applyWorkspaceTitlebarVisibility() {
        let shouldShow = showsWorkspaceTitlebar
        view.isHidden = !shouldShow
        if !shouldShow {
            preferredContentSize = .zero
            containerView.frame = .zero
            hostingView.frame = .zero
        }
    }

    func toggleNotificationsPopover(animated: Bool = true, externalAnchor: NSView? = nil) {
        if notificationsPopover.isShown {
            notificationsPopover.performClose(nil)
            return
        }
        // c12: with no anchor given (the shortcut, the menu), open from this
        // window's sidebar bell; the title bar has no bell.
        let externalAnchor = externalAnchor
            ?? SidebarNotificationsAnchor.view(in: view.window ?? hostingView.window ?? NSApp.keyWindow)
        guard let window = externalAnchor?.window ?? view.window ?? hostingView.window ?? NSApp.keyWindow,
              let contentView = window.contentView else { return }
        restoreFeedFocusOnClose = true
        let projection = FeedProjectionBridge.shared.snapshot()
        let model = FeedQuickViewModel(
            initialFilter: FeedQuickViewSnapshot(projection: projection).openingFilter
        )
        model.onOpen = { [weak self] target in
            guard let self, let app = AppDelegate.shared, app.resolveFeedTarget(target) != nil else { return false }
            // Raising the destination can close the popover synchronously. Disable
            // origin restoration before that transition, not after open returns.
            self.restoreFeedFocusOnClose = false
            let opened = app.operatorOpenAttentionTarget(target)
            if !opened { self.restoreFeedFocusOnClose = true }
            return opened
        }
        model.onOpened = { [weak self] in
            self?.restoreFeedFocusOnClose = false
            self?.notificationsPopover.performClose(nil)
        }
        feedModel = model
        updateFeedSnapshot(projection)
        feedKeyboard.start(window: window) { [weak self, weak model] action in
            switch action {
            case .move(let delta): model?.move(delta)
            case .open: model?.openSelected()
            case .toggleFilter: model?.toggleFilter()
            case .cancel: self?.notificationsPopover.performClose(nil)
            case .consume: break
            }
        }
        feedSubscription = FeedProjectionBridge.shared.snapshots.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateFeedSnapshot($0) }
        feedClock = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.updateFeedSnapshot(FeedProjectionBridge.shared.snapshot())
        }
        let hostingController = NSHostingController(rootView: FeedQuickView(model: model))
        hostingController.preferredContentSize = FeedQuickViewGeometry.size
        hostingController.view.wantsLayer = true
        hostingController.view.layer?.backgroundColor = .clear
        notificationsPopover.contentViewController = hostingController

        // Force layout to ensure geometry is current.
        contentView.layoutSubtreeIfNeeded()

        // Use external anchor (e.g. fullscreen sidebar controls) if provided.
        if let externalAnchor, externalAnchor.window != nil {
            externalAnchor.superview?.layoutSubtreeIfNeeded()
            let anchorRect = externalAnchor.convert(externalAnchor.bounds, to: contentView)
            if !anchorRect.isEmpty {
                notificationsPopover.animates = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                notificationsPopover.show(relativeTo: anchorRect, of: contentView, preferredEdge: .maxY)
                postNotificationsPopoverVisibilityDidChange(isShown: true)
                return
            }
        }

        if let anchorView = viewModel.notificationsAnchorView, anchorView.window != nil, !isHidden {
            anchorView.superview?.layoutSubtreeIfNeeded()
            let anchorRect = anchorView.convert(anchorView.bounds, to: contentView)
            if !anchorRect.isEmpty {
                notificationsPopover.animates = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                notificationsPopover.show(relativeTo: anchorRect, of: contentView, preferredEdge: .maxY)
                postNotificationsPopoverVisibilityDidChange(isShown: true)
                return
            }
        }

        // Fallback: position near top-left of the window content.
        let bounds = contentView.bounds
        let anchorRect = NSRect(x: 12, y: bounds.maxY - 8, width: 1, height: 1)
        notificationsPopover.animates = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        notificationsPopover.show(relativeTo: anchorRect, of: contentView, preferredEdge: .maxY)
        postNotificationsPopoverVisibilityDidChange(isShown: true)
    }

    func dismissNotificationsPopover() {
        if notificationsPopover.isShown {
            notificationsPopover.performClose(nil)
        }
    }

    private func makeNotificationsPopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = true
        popover.delegate = self
        // Content view controller is set dynamically in toggleNotificationsPopover
        return popover
    }

    private func updateFeedSnapshot(_ projection: FeedProjectionSnapshot) {
        guard let feedModel else { return }
        let previousSelectedRow = feedModel.rows.first { $0.panelID == feedModel.selection.selectedPanelID }
        var titles: [UUID: String] = [:]
        for row in projection.rows {
            let target = AttentionOrder.Target(workspaceID: row.workspaceID, panelID: row.panelID)
            if let (_, workspace) = AppDelegate.shared?.resolveFeedTarget(target) {
                titles[row.panelID] = workspace.title + " · " + (workspace.panelTitle(panelId: row.panelID) ?? "—")
            }
        }
        feedModel.apply(.init(projection: projection, titles: titles, now: Date(), loading: false))
        if let row = previousSelectedRow,
           !feedModel.rows.contains(where: { $0.panelID == row.panelID }),
           AppDelegate.shared?.resolveFeedTarget(.init(workspaceID: row.workspaceID, panelID: row.panelID)) == nil {
            feedModel.markUnavailable()
        }
    }

    func handleFeedQuickViewKey(_ event: NSEvent) -> Bool {
        guard notificationsPopover.isShown else { return false }
        feedKeyboard.popoverWindow = notificationsPopover.contentViewController?.view.window
        return feedKeyboard.handle(event)
    }

    func popoverDidShow(_ notification: Notification) {
        feedKeyboard.popoverWindow = notificationsPopover.contentViewController?.view.window
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        feedSubscription?.cancel()
        feedSubscription = nil
        feedClock?.invalidate()
        feedClock = nil
        feedKeyboard.stop(restoreFocus: restoreFeedFocusOnClose)
        feedModel = nil
        // Clear the content view controller to stop SwiftUI observers when popover is hidden
        notificationsPopover.contentViewController = nil
        postNotificationsPopoverVisibilityDidChange(isShown: false)
    }
}

@MainActor
final class UpdateTitlebarAccessoryController {
    private weak var updateViewModel: UpdateViewModel?
    private var didStart = false
    private let attachedWindows = NSHashTable<NSWindow>.weakObjects()
    private var observers: [NSObjectProtocol] = []
    private var pendingAttachRetries: [ObjectIdentifier: Int] = [:]
    private var startupScanWorkItems: [DispatchWorkItem] = []
    private let controlsIdentifier = NSUserInterfaceItemIdentifier("cmux.titlebarControls")
    private let controlsControllers = NSHashTable<TitlebarControlsAccessoryViewController>.weakObjects()

    init(viewModel: UpdateViewModel) {
        self.updateViewModel = viewModel
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        attachToExistingWindows()
        installObservers()
        scheduleStartupWindowScans()
    }

    func attach(to window: NSWindow) {
        attachIfNeeded(to: window)
    }

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeMainNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            Task { @MainActor [weak self] in
                self?.attachIfNeeded(to: window)
            }
        })

        observers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            Task { @MainActor [weak self] in
                self?.attachIfNeeded(to: window)
            }
        })

        // We intentionally do not rely on "window became visible" notifications here:
        // AppKit does not provide a stable cross-SDK API for this. Startup scans handle this case.
    }

    private func attachToExistingWindows() {
        for window in NSApp.windows {
            attachIfNeeded(to: window)
        }
    }

    private func scheduleStartupWindowScans() {
        // We want to be robust to SwiftUI/AppKit timing and to XCTest automation. Scanning
        // NSApp.windows briefly at startup is cheap and ensures accessories are attached even
        // if key/main/visible notifications are missed.
        let delays: [TimeInterval] = [0.05, 0.15, 0.3, 0.6, 1.0, 2.0, 3.0]
        for delay in delays {
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.attachToExistingWindows()
                }
#if DEBUG
                let env = ProcessInfo.processInfo.environment
                if env["CMUX_UI_TEST_MODE"] == "1" {
                    let ids = NSApp.windows.map { $0.identifier?.rawValue ?? "<nil>" }
                    let delayText = String(format: "%.2f", delay)
                    UpdateLogStore.shared.append("startup window scan (delay=\(delayText)) count=\(NSApp.windows.count) ids=\(ids.joined(separator: ","))")
                }
#endif
            }
            startupScanWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func attachIfNeeded(to window: NSWindow) {
        guard !isSettingsWindow(window) else { return }

        // Window identifiers are assigned by SwiftUI via WindowAccessor, which can run
        // after didBecomeKey/didBecomeMain notifications. Retry briefly to avoid missing
        // attaching accessories (notably in UI tests).
        if !isMainTerminalWindow(window) {
            retryAttach(to: window)
            return
        }

        guard !WorkspacePresentationModeSettings.isMinimal() else {
            pendingAttachRetries.removeValue(forKey: ObjectIdentifier(window))
            removeAccessoryIfPresent(from: window)
            return
        }

        guard !attachedWindows.contains(window) else {
            pendingAttachRetries.removeValue(forKey: ObjectIdentifier(window))
            return
        }

        if !window.titlebarAccessoryViewControllers.contains(where: { $0.view.identifier == controlsIdentifier }) {
            guard let sidebarState = AppDelegate.shared?.sidebarState(for: window) else {
                retryAttach(to: window)
                return
            }
            let controls = TitlebarControlsAccessoryViewController(
                notificationStore: TerminalNotificationStore.shared,
                sidebarState: sidebarState
            )
            controls.layoutAttribute = .left
            controls.view.identifier = controlsIdentifier
            window.addTitlebarAccessoryViewController(controls)
            controlsControllers.add(controls)
        }

        attachedWindows.add(window)
        pendingAttachRetries.removeValue(forKey: ObjectIdentifier(window))

#if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["CMUX_UI_TEST_MODE"] == "1" {
            let ident = window.identifier?.rawValue ?? "<nil>"
            UpdateLogStore.shared.append("attached titlebar accessories to window id=\(ident)")
        }
#endif
    }

    private func retryAttach(to window: NSWindow) {
        let key = ObjectIdentifier(window)
        let attempts = pendingAttachRetries[key, default: 0]
        guard attempts < 40 else {
            pendingAttachRetries.removeValue(forKey: key)
            return
        }
        pendingAttachRetries[key] = attempts + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak window] in
            Task { @MainActor [weak self, weak window] in
                guard let self, let window else { return }
                self.attachIfNeeded(to: window)
            }
        }
    }

    private func removeAccessoryIfPresent(from window: NSWindow) {
        let matchingIndices = window.titlebarAccessoryViewControllers.indices.reversed().filter { index in
            window.titlebarAccessoryViewControllers[index].view.identifier == controlsIdentifier
        }
        guard !matchingIndices.isEmpty || attachedWindows.contains(window) else { return }

        for index in matchingIndices {
            let accessory = window.titlebarAccessoryViewControllers[index]
            if let controls = accessory as? TitlebarControlsAccessoryViewController {
                controls.dismissNotificationsPopover()
            }
            window.removeTitlebarAccessoryViewController(at: index)
        }

        attachedWindows.remove(window)
        pendingAttachRetries.removeValue(forKey: ObjectIdentifier(window))
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            window.contentView?.needsLayout = true
            window.contentView?.superview?.needsLayout = true
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.invalidateShadow()
        }

#if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["CMUX_UI_TEST_MODE"] == "1" {
            let ident = window.identifier?.rawValue ?? "<nil>"
            UpdateLogStore.shared.append("removed titlebar accessories from window id=\(ident)")
        }
#endif
    }

    private func isSettingsWindow(_ window: NSWindow) -> Bool {
        if window.identifier?.rawValue == "cmux.settings" {
            return true
        }
        return window.title == "Settings"
    }

    private func isMainTerminalWindow(_ window: NSWindow) -> Bool {
        guard let raw = window.identifier?.rawValue else { return false }
        return raw == "cmux.main" || raw.hasPrefix("cmux.main.")
    }

    private func preferredNotificationsController(
        from controllers: [TitlebarControlsAccessoryViewController],
        preferShownPopover: Bool
    ) -> TitlebarControlsAccessoryViewController? {
        if let keyWindow = NSApp.keyWindow,
           let match = controllers.first(where: { $0.view.window === keyWindow }) {
            return match
        }
        if let keyMain = NSApp.windows.first(where: { $0.isKeyWindow && isMainTerminalWindow($0) }),
           let match = controllers.first(where: { $0.view.window === keyMain }) {
            return match
        }
        if preferShownPopover,
           let shown = controllers.first(where: { $0.popoverIsShownForTesting }) {
            return shown
        }
        return controllers.first
    }

    func toggleNotificationsPopover(animated: Bool = true, anchorView: NSView? = nil) {
        let controllers = controlsControllers.allObjects
        guard !controllers.isEmpty else { return }

        // If an external anchor is provided (e.g. fullscreen sidebar controls),
        // use it for popover positioning instead of the hidden titlebar accessory.
        if let anchorView, anchorView.window != nil {
            let target = preferredNotificationsController(from: controllers, preferShownPopover: true)
            for controller in controllers where controller !== target {
                controller.dismissNotificationsPopover()
            }
            target?.toggleNotificationsPopover(animated: animated, externalAnchor: anchorView)
            return
        }

        let target = preferredNotificationsController(from: controllers, preferShownPopover: true)
        for controller in controllers {
            if controller !== target {
                controller.dismissNotificationsPopover()
            }
        }
        target?.toggleNotificationsPopover(animated: animated)
    }

    func isNotificationsPopoverShown() -> Bool {
        controlsControllers.allObjects.contains(where: { $0.popoverIsShownForTesting })
    }

    func handleFeedQuickViewKey(_ event: NSEvent) -> Bool {
        controlsControllers.allObjects.contains { $0.handleFeedQuickViewKey(event) }
    }

    @discardableResult
    func dismissNotificationsPopoverIfShown() -> Bool {
        let controllers = controlsControllers.allObjects
        var dismissed = false
        for controller in controllers where controller.popoverIsShownForTesting {
            controller.dismissNotificationsPopover()
            dismissed = true
        }
        return dismissed
    }

    func showNotificationsPopover(animated: Bool = true) {
        let controllers = controlsControllers.allObjects
        guard !controllers.isEmpty else { return }

        let target = preferredNotificationsController(from: controllers, preferShownPopover: false)
        for controller in controllers {
            if controller !== target {
                controller.dismissNotificationsPopover()
            }
        }
        guard let target else { return }
        if target.popoverIsShownForTesting {
            return
        }
        target.toggleNotificationsPopover(animated: animated)
    }
}
