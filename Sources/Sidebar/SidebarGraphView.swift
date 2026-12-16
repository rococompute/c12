import AppKit
import Bonsplit
import Combine
import CoreText
import Observation
import SwiftUI
import WebKit

/// c12: the sidebar's graph view. The sidebar's Toggle View button swaps the
/// group and workspace list for this: the window as a d3 force-directed
/// graph (`Resources/sidebar-graph`). Groups and ungrouped workspaces are
/// separate grey roots. Descendants become lighter toward white and grow
/// one radius step per visible link. A group's sole workspace is collapsed, linking
/// the group directly to that workspace's panes and then their surfaces (tabs).
/// Clicking a workspace selects it, as a card click does; clicking a group
/// focuses it, as its header does; clicking a pane or surface selects its
/// workspace and focuses that surface. Paired Agora participant tabs always
/// target the agent, while ordinary panes target their selected tab.
enum SidebarGraphSettings {
    /// Whether the sidebar shows the graph instead of the list (all windows).
    static let showGraphKey = "c12.sidebarShowsGraph"
    static let showLabelsKey = "c12.sidebarGraphShowsLabels"
}

/// Native controls use the graph's terminal font, including its bundled default.
@MainActor
enum SidebarGraphFont {
    private static let registerBundledFont: Void = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent(
            "sidebar-graph/vendor/fonts/jetbrains-mono-regular.ttf"
        ) else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    static func nativeFontName(families: [String]) -> String {
        _ = registerBundledFont
        for family in families.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !family.isEmpty {
            if let font = NSFont(name: family, size: 12)
                ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 12) {
                return font.fontName
            }
        }
        return NSFont(name: "JetBrainsMono-Regular", size: 12)?.fontName
            ?? NSFont.c12(ofSize: 12, weight: .regular).fontName
    }
}

extension Notification.Name {
    /// Agora added or removed a market (Market) workspace in the window
    /// whose `WorkspaceManager` is the notification's object. That window's
    /// graph fits itself again, as a double click on empty space does, once
    /// the change has been drawn. Other graph updates leave the camera alone.
    static let sidebarGraphAgoraDatabasesChanged = Notification.Name("c12.sidebarGraph.agoraDatabasesChanged")
    static let sidebarGraphAgoraThreadCIChanged = Notification.Name("c12.sidebarGraph.agoraThreadCIChanged")
    static let sidebarGraphAgoraMarketsChanged = Notification.Name("c12.sidebarGraph.agoraMarketsChanged")
}

@MainActor @Observable
final class AgoraGraphPlacement {
    static let shared = AgoraGraphPlacement()
    /// Participants Agora placed on a remote compute host, keyed by root, run
    /// and participant only.
    var remoteParticipants = Set<AgoraObserverDescriptor>()
    var completedThreadPlans = Set<String>()

    /// Whether a view shows something running on a remote host: any stream of
    /// a remote participant (agent, Market node or browser). Plans and
    /// overviews have no stream and stay local.
    func isRemote(_ observer: AgoraObserverDescriptor) -> Bool {
        guard observer.stream != nil, let participant = observer.participant else { return false }
        return remoteParticipants.contains(.init(root: observer.root, market: observer.market, participant: participant))
    }
}

struct SidebarGraphPayload: Encodable, Equatable {
    struct Theme: Encodable, Equatable {
        let ink: String
        let muted: String
        let edge: String
        let accent: String
        let surface: String
        var done = BrandColors.goldHex
        let waiting: String
        let fontSize: Double
        /// The terminal's `font-family` list; empty for Ghostty's default
        /// (JetBrains Mono, which the page bundles).
        let fontFamilies: [String]
    }

    struct Surface: Encodable, Equatable {
        let id: String
        let title: String
        /// "terminal", "browser", "markdown", ...
        let type: String
        let focused: Bool
        let waiting: Bool
        /// Pair Agora's agent/node observers by identity, never by tab title.
        var agoraObserver: AgoraObserverDescriptor? = nil
        var remoteCompute: Bool = false
        /// Bind plan layout to the actual document, including renamed tabs.
        var filePath: String? = nil
        var completedThreadPlan: Bool = false
    }

    struct Pane: Encodable, Equatable {
        let id: String
        /// The surface a click on the pane focuses: its selected tab.
        let selectedSurfaceId: String?
        let focused: Bool
        let surfaces: [Surface]
    }

    struct Member: Encodable, Equatable {
        let id: String
        let title: String
        let color: String?
        var orchestrator = false
        /// An Agora thread's CI, "waiting" or "running": a node of its own.
        var ci: String? = nil
        let panes: [Pane]
    }

    struct Item: Encodable, Equatable {
        let kind: String
        let id: String
        var name: String? = nil
        var title: String? = nil
        let color: String?
        var isAgora: Bool? = nil
        var members: [Member]? = nil
        var databases: [AgoraDatabaseNode]? = nil
        var panes: [Pane]? = nil
    }

    let theme: Theme
    let selectedId: String?
    /// Changes each time Agora adds or removes a market in this window; the
    /// page fits the graph when it changes.
    let recenter: Int
    let emptyText: String
    let items: [Item]

    @MainActor
    static func make(manager: WorkspaceManager, colorScheme: ColorScheme, recenter: Int = 0) -> SidebarGraphPayload {
        let workspacesById = Dictionary(manager.workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func color(_ hex: String?) -> String? {
            guard let hex, let ns = WorkspaceColorSettings.displayNSColor(hex: hex, colorScheme: colorScheme) else { return nil }
            return ns.hexString()
        }
        let projection = manager.workspaceSidebarProjection
        let items: [Item] = projection.compactMap { item in
            switch item {
            case .group(let group, let memberIds):
                let members = memberIds.compactMap { id -> Member? in
                    guard let ws = workspacesById[id] else { return nil }
                    return Member(id: id.uuidString, title: ws.title, color: color(ws.customColor),
                                  orchestrator: AppDelegate.shared?.agoraIntegration?.isOrchestratorWorkspace(id) == true,
                                  ci: AppDelegate.shared?.agoraIntegration?.threadCI(for: id),
                                  panes: panes(of: ws))
                }
                return Item(kind: "group", id: group.id.uuidString, name: group.sidebarName,
                            color: color(group.color), isAgora: group.isAgora, members: members,
                            databases: AppDelegate.shared?.agoraIntegration?.databaseNodes(for: group.id))
            case .workspace(let id):
                guard let ws = workspacesById[id] else { return nil }
                return Item(kind: "workspace", id: id.uuidString, title: ws.title, color: color(ws.customColor),
                            panes: panes(of: ws))
            }
        }
        let dark = colorScheme == .dark
        let theme = Theme(
            // c12: Everforest Dark Soft tones (fg, grey2, bg4, bg2).
            ink: dark ? "#D3C6AA" : "#1F1F1F",
            muted: dark ? "#9DA9A0" : "#6E6E6E",
            edge: dark ? "#555F66" : "#C4C4C4",
            accent: PanelFocusBorder.color(workspace: manager.selectedWorkspace, focused: true).hexString(),
            surface: dark ? "#434F55" : "#FFFFFF",
            waiting: dark ? BrandColors.accentHex : BrandColors.accentLightHex,
            fontSize: Double(GhosttyApp.shared.configuredFontSizePoints() ?? Float(GhosttyConfig.load().fontSize)),
            fontFamilies: GhosttyConfig.load().fontFamilies
        )
        return SidebarGraphPayload(
            theme: theme,
            selectedId: manager.selectedWorkspaceId?.uuidString,
            recenter: recenter,
            emptyText: String(localized: "sidebar.graph.empty", defaultValue: "No workspaces"),
            items: items
        )
    }

    /// A workspace's panes in layout order, each with its tabs in tab order.
    /// Reads bonsplit's observable state, so SidebarGraphModel's observation
    /// tracking sees splits, closed panes and moved tabs.
    @MainActor
    static func panes(of workspace: Workspace) -> [Pane] {
        let controller = workspace.bonsplitController
        let focusedPaneId = controller.focusedPaneId
        let focusedPanelId = workspace.focusedPanelId
        return controller.allPaneIds.map { paneId in
            let selectedTabId = controller.selectedTab(inPane: paneId)?.id
            var selectedSurfaceId: String?
            let surfaces: [Surface] = controller.tabs(inPane: paneId).compactMap { tab in
                guard let panelId = workspace.tabIdFromBonsplitTabId(tab.id),
                      let panel = workspace.panels[panelId] else { return nil }
                if tab.id == selectedTabId { selectedSurfaceId = panelId.uuidString }
                let observer = panel.agoraPanelObserver ??
                    AppDelegate.shared?.agoraIntegration?.browserObserver(at: (panel as? BrowserPanel)?.currentURL)
                let filePath = (panel as? MarkdownPanel)?.filePath
                return Surface(
                    id: panelId.uuidString,
                    title: workspace.panelTitle(panelId: panelId) ?? panel.displayTitle,
                    type: panel.panelType.rawValue,
                    focused: panelId == focusedPanelId,
                    waiting: tab.activityState == .waiting,
                    agoraObserver: observer,
                    remoteCompute: observer.map { AgoraGraphPlacement.shared.isRemote($0) } ?? false,
                    filePath: filePath,
                    completedThreadPlan: filePath.map { AgoraGraphPlacement.shared.completedThreadPlans.contains($0) } ?? false
                )
            }
            return Pane(id: paneId.id.uuidString,
                        selectedSurfaceId: selectedSurfaceId ?? surfaces.first?.id,
                        focused: paneId == focusedPaneId,
                        surfaces: surfaces)
        }
    }
}

/// Rebuilds the payload when anything the graph draws changes: the window's
/// workspaces (whose order is the root order), groups and selection, and each workspace's title,
/// colour and group. Coalesced to one rebuild per run-loop turn.
@MainActor
final class SidebarGraphModel: ObservableObject {
    @Published private(set) var payload: SidebarGraphPayload?
    private weak var manager: WorkspaceManager?
    private var colorScheme: ColorScheme = .dark
    private var managerSubscriptions = Set<AnyCancellable>()
    private var workspaceSubscriptions = Set<AnyCancellable>()
    private var rebuildScheduled = false
    private var recenter = 0

    func attach(manager: WorkspaceManager, colorScheme: ColorScheme) {
        self.colorScheme = colorScheme
        guard self.manager !== manager else {
            scheduleRebuild()
            return
        }
        self.manager = manager
        managerSubscriptions.removeAll()
        manager.$workspaces
            .sink { [weak self] workspaces in
                self?.observe(workspaces)
                self?.scheduleRebuild()
            }
            .store(in: &managerSubscriptions)
        manager.$workspaceGroups.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &managerSubscriptions)
        manager.$storedSelectedWorkspaceId.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &managerSubscriptions)
        NotificationCenter.default.publisher(for: .sidebarGraphAgoraDatabasesChanged, object: manager)
            .sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &managerSubscriptions)
        NotificationCenter.default.publisher(for: .sidebarGraphAgoraThreadCIChanged, object: manager)
            .sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &managerSubscriptions)
        NotificationCenter.default.publisher(for: .sidebarGraphAgoraMarketsChanged, object: manager)
            .sink { [weak self] _ in
                self?.recenter &+= 1
                self?.scheduleRebuild()
            }
            .store(in: &managerSubscriptions)
    }

    func setColorScheme(_ scheme: ColorScheme) {
        guard scheme != colorScheme else { return }
        colorScheme = scheme
        scheduleRebuild()
    }

    private func observe(_ workspaces: [Workspace]) {
        workspaceSubscriptions.removeAll()
        for ws in workspaces {
            ws.$title.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
            ws.$customColor.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
            ws.$groupId.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
            // Surfaces and their titles. Panes, tab order and focus are
            // bonsplit's observable state, tracked in rebuild().
            ws.$panels.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
            ws.$panels.map { panels in
                Publishers.MergeMany(panels.values.compactMap { panel -> AnyPublisher<Void, Never>? in
                    guard let markdown = panel as? MarkdownPanel else { return nil }
                    return markdown.$filePath.map { _ in () }.eraseToAnyPublisher()
                })
            }.switchToLatest().sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
            ws.$panelTitles.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
            ws.$panelCustomTitles.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &workspaceSubscriptions)
        }
    }

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        // @Published fires in willSet; read the model after the change lands.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            guard let manager = self.manager else { return }
            let scheme = self.colorScheme
            let recenter = self.recenter
            // Track the @Observable state the payload reads (bonsplit's panes,
            // tabs and focus) and rebuild when any of it changes.
            let next = withObservationTracking {
                SidebarGraphPayload.make(manager: manager, colorScheme: scheme, recenter: recenter)
            } onChange: { [weak self] in
                DispatchQueue.main.async { self?.scheduleRebuild() }
            }
            if next != self.payload { self.payload = next }
        }
    }
}

struct SidebarGraphView: View {
    @ObservedObject var workspaceManager: WorkspaceManager
    let onSelectWorkspace: (UUID) -> Void
    let onSelectGroup: (UUID) -> Void
    /// A pane or surface click: select the workspace, focus the surface.
    let onFocusSurface: (_ workspaceId: UUID, _ surfaceId: UUID) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model = SidebarGraphModel()
    @AppStorage(SidebarGraphSettings.showLabelsKey) private var showsLabels = true

    var body: some View {
        SidebarGraphWebView(payload: model.payload, showsLabels: showsLabels, onMessage: handle)
            .onAppear { model.attach(manager: workspaceManager, colorScheme: colorScheme) }
            .onChange(of: colorScheme) { _, scheme in model.setColorScheme(scheme) }
            .accessibilityIdentifier("SidebarGraphView")
    }

    private func handle(_ message: [String: Any]) {
        if message["type"] as? String == "toggleDatabase",
           let raw = message["group"] as? String, let group = UUID(uuidString: raw),
           let database = message["id"] as? String {
            AppDelegate.shared?.agoraIntegration?.toggleDatabase(database, group: group)
            return
        }
        guard message["type"] as? String == "select",
              let raw = message["id"] as? String, let id = UUID(uuidString: raw) else {
#if DEBUG
            if message["type"] as? String == "error" {
                dlog("sidebar.graph.error \(message["message"] as? String ?? "")")
            }
#endif
            return
        }
        switch message["kind"] as? String {
        case "workspace": onSelectWorkspace(id)
        case "group": onSelectGroup(id)
        case "pane", "surface":
            guard let rawWorkspace = message["workspaceId"] as? String,
                  let workspaceId = UUID(uuidString: rawWorkspace),
                  let rawSurface = message["surfaceId"] as? String,
                  let surfaceId = UUID(uuidString: rawSurface) else { return }
            onFocusSurface(workspaceId, surfaceId)
        default: break
        }
    }
}

/// What the graph's node colours mean: two rows of three at the right end of
/// the sidebar footer, as tall as the Help and bell buttons beside it. It is
/// native because the footer covers the bottom of the sidebar, where the page
/// can't draw. The colours are graph.js's `COLORS`.
struct SidebarGraphLegend: View {
    let height: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private struct Entry: Identifiable {
        let id: String
        let word: String
        let color: Color
    }

    private var rows: [[Entry]] {
        func color(_ hex: String) -> Color { Color(nsColor: NSColor(hex: hex) ?? .labelColor) }
        return [
            [
                Entry(id: "focused", word: String(localized: "sidebar.graph.legend.focused", defaultValue: "Focused"), color: cmuxAccentColor()),
                Entry(id: "remote", word: String(localized: "sidebar.graph.legend.remote", defaultValue: "Remote"), color: color("#D699B6")),
                Entry(id: "browser", word: String(localized: "sidebar.graph.legend.browser", defaultValue: "Browser"), color: color("#7FBBB3")),
            ],
            [
                Entry(id: "waiting", word: String(localized: "sidebar.graph.legend.waiting", defaultValue: "Waiting"), color: cmuxAccentColor()),
                Entry(id: "ci", word: String(localized: "sidebar.graph.legend.ci", defaultValue: "CI"), color: color("#E69875")),
                Entry(id: "database", word: String(localized: "sidebar.graph.legend.database", defaultValue: "Database"), color: color(BrandColors.goldHex)),
            ],
        ]
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row]) { entry in
                        HStack(spacing: 5) {
                            dot(entry)
                            Text(verbatim: entry.word)
                                .font(.c12(size: 10))
                                .foregroundStyle(colorScheme == .dark ? BrandColors.whiteSwiftUI : Color.primary)
                                .lineLimit(1)
                        }
                        .frame(height: height / 2)
                    }
                }
            }
        }
        .fixedSize()
        // The icons stop short of their buttons' bottom edge; this puts the
        // lower row's baseline level with them.
        .offset(y: -4)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("SidebarGraphLegend")
    }

    /// Waiting shares the focus colour and pulses in the graph; here it is
    /// the faint half of that pulse, ringed, so nothing animates all the time.
    private func dot(_ entry: Entry) -> some View {
        let waiting = entry.id == "waiting"
        return Circle()
            .fill(entry.color.opacity(waiting ? 0.3 : 1))
            .overlay { if waiting { Circle().strokeBorder(entry.color, lineWidth: 1) } }
            .frame(width: 7, height: 7)
    }
}

/// The page itself: a transparent WKWebView over the sidebar's backdrop,
/// reading only the bundled `sidebar-graph` folder.
struct SidebarGraphWebView: NSViewRepresentable {
    let payload: SidebarGraphPayload?
    let showsLabels: Bool
    let onMessage: ([String: Any]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(WeakScriptHandler(context.coordinator), name: "c12graph")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.onMessage = onMessage
        context.coordinator.wheelMonitor.onZoom = { [weak coordinator = context.coordinator] point, pixels in
            coordinator?.zoom(at: point, deltaPixels: pixels) ?? false
        }
        context.coordinator.wheelMonitor.attach(to: webView)
        if let root = Bundle.main.resourceURL?.appendingPathComponent("sidebar-graph", isDirectory: true) {
            webView.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onMessage = onMessage
        context.coordinator.push(payload, showsLabels: showsLabels)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.wheelMonitor.stop()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "c12graph")
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let wheelMonitor = SidebarGraphWheelMonitor()
        weak var webView: WKWebView?
        var onMessage: (([String: Any]) -> Void)?
        private var ready = false
        private var pending: SidebarGraphPayload?
        private var sent: SidebarGraphPayload?

        func zoom(at point: NSPoint, deltaPixels: Double) -> Bool {
            guard ready, let webView,
                  point.x.isFinite, point.y.isFinite, deltaPixels.isFinite else { return false }
            if deltaPixels != 0 {
                webView.evaluateJavaScript("window.c12Graph && window.c12Graph.zoomAt(\(point.x), \(point.y), \(deltaPixels));", completionHandler: nil)
            }
            return true
        }

        private var showsLabels = true
        private var sentLabels: Bool?

        func push(_ payload: SidebarGraphPayload?, showsLabels: Bool) {
            self.showsLabels = showsLabels
            pending = payload
            flush()
        }

        private func flush() {
            if ready, let webView, sentLabels != showsLabels {
                webView.evaluateJavaScript("document.documentElement.classList.toggle('hide-node-labels', \(!showsLabels));", completionHandler: nil)
                sentLabels = showsLabels
            }
            guard ready, let payload = pending, payload != sent, let webView,
                  let data = try? JSONEncoder().encode(payload),
                  let json = String(data: data, encoding: .utf8) else { return }
            sent = payload
            webView.evaluateJavaScript("window.c12Graph && window.c12Graph.render(\(json));", completionHandler: nil)
            if let emptyData = try? JSONEncoder().encode(payload.emptyText),
               let emptyJSON = String(data: emptyData, encoding: .utf8) {
                webView.evaluateJavaScript("document.getElementById('empty').textContent = \(emptyJSON);", completionHandler: nil)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if body["type"] as? String == "ready" {
                ready = true
                sentLabels = nil
                sent = nil
                flush()
                return
            }
            onMessage?(body)
        }

        // The page reads only its own bundled files; any other navigation
        // (a link, a dropped file) is refused.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let root = Bundle.main.resourceURL?.appendingPathComponent("sidebar-graph", isDirectory: true).standardizedFileURL.path
            if let url = navigationAction.request.url, url.isFileURL, let root,
               url.standardizedFileURL.path.hasPrefix(root) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            sent = nil
            webView.reload()
        }
    }

    /// WKUserContentController retains its handlers; this breaks the cycle
    /// web view → controller → coordinator → web view.
    @MainActor
    final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
        weak var target: (any WKScriptMessageHandler)?
        init(_ target: any WKScriptMessageHandler) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}
