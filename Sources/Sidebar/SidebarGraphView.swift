import AppKit
import Bonsplit
import Combine
import SwiftUI
import WebKit

/// c12: the sidebar's graph view. The sidebar's Toggle View button swaps the
/// group and workspace list for this: the window's groups and workspaces
/// drawn with sigma.js (`Resources/sidebar-graph`), the window in the centre,
/// its root items around it and each group's workspaces around the group.
/// Clicking a workspace selects it, as a card click does; clicking a group
/// focuses it, as its header does.
enum SidebarGraphSettings {
    /// Whether the sidebar shows the graph instead of the list (all windows).
    static let showGraphKey = "c12.sidebarShowsGraph"
}

struct SidebarGraphPayload: Encodable, Equatable {
    struct Theme: Encodable, Equatable {
        let ink: String
        let muted: String
        let edge: String
        let accent: String
        let surface: String
    }

    struct Member: Encodable, Equatable {
        let id: String
        let title: String
        let color: String?
    }

    struct Item: Encodable, Equatable {
        let kind: String
        let id: String
        var name: String? = nil
        var title: String? = nil
        let color: String?
        var members: [Member]? = nil
    }

    let theme: Theme
    let selectedId: String?
    let emptyText: String
    let items: [Item]

    @MainActor
    static func make(manager: WorkspaceManager, colorScheme: ColorScheme) -> SidebarGraphPayload {
        let workspacesById = Dictionary(manager.workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func color(_ hex: String?) -> String? {
            guard let hex, let ns = WorkspaceColorSettings.displayNSColor(hex: hex, colorScheme: colorScheme) else { return nil }
            return ns.hexString()
        }
        let items: [Item] = manager.workspaceSidebarProjection.compactMap { item in
            switch item {
            case .group(let group, let memberIds):
                let members = memberIds.compactMap { id -> Member? in
                    guard let ws = workspacesById[id] else { return nil }
                    return Member(id: id.uuidString, title: ws.title, color: color(ws.customColor))
                }
                return Item(kind: "group", id: group.id.uuidString, name: group.name,
                            color: color(group.color), members: members)
            case .workspace(let id):
                guard let ws = workspacesById[id] else { return nil }
                return Item(kind: "workspace", id: id.uuidString, title: ws.title, color: color(ws.customColor))
            }
        }
        let dark = colorScheme == .dark
        let theme = Theme(
            ink: dark ? "#E6E6E6" : "#1F1F1F",
            muted: dark ? "#8C8C8C" : "#6E6E6E",
            edge: dark ? "#4A4A4A" : "#C4C4C4",
            accent: cmuxAccentNSColor().hexString(),
            surface: dark ? "#262626" : "#FFFFFF"
        )
        return SidebarGraphPayload(
            theme: theme,
            selectedId: manager.selectedWorkspaceId?.uuidString,
            emptyText: String(localized: "sidebar.graph.empty", defaultValue: "No workspaces"),
            items: items
        )
    }
}

/// Rebuilds the payload when anything the graph draws changes: the window's
/// workspaces, groups, root order and selection, and each workspace's title,
/// colour and group. Coalesced to one rebuild per run-loop turn.
@MainActor
final class SidebarGraphModel: ObservableObject {
    @Published private(set) var payload: SidebarGraphPayload?
    private weak var manager: WorkspaceManager?
    private var colorScheme: ColorScheme = .dark
    private var managerSubscriptions = Set<AnyCancellable>()
    private var workspaceSubscriptions = Set<AnyCancellable>()
    private var rebuildScheduled = false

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
        manager.$workspaceRootOrder.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &managerSubscriptions)
        manager.$storedSelectedWorkspaceId.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &managerSubscriptions)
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
            let next = SidebarGraphPayload.make(manager: manager, colorScheme: self.colorScheme)
            if next != self.payload { self.payload = next }
        }
    }
}

struct SidebarGraphView: View {
    @ObservedObject var workspaceManager: WorkspaceManager
    let onSelectWorkspace: (UUID) -> Void
    let onSelectGroup: (UUID) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model = SidebarGraphModel()

    var body: some View {
        SidebarGraphWebView(payload: model.payload, onMessage: handle)
            .onAppear { model.attach(manager: workspaceManager, colorScheme: colorScheme) }
            .onChange(of: colorScheme) { _, scheme in model.setColorScheme(scheme) }
            .accessibilityIdentifier("SidebarGraphView")
    }

    private func handle(_ message: [String: Any]) {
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
        default: break
        }
    }
}

/// The page itself: a transparent WKWebView over the sidebar's backdrop,
/// reading only the bundled `sidebar-graph` folder.
struct SidebarGraphWebView: NSViewRepresentable {
    let payload: SidebarGraphPayload?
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
        if let root = Bundle.main.resourceURL?.appendingPathComponent("sidebar-graph", isDirectory: true) {
            webView.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onMessage = onMessage
        context.coordinator.push(payload)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "c12graph")
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var onMessage: (([String: Any]) -> Void)?
        private var ready = false
        private var pending: SidebarGraphPayload?
        private var sent: SidebarGraphPayload?

        func push(_ payload: SidebarGraphPayload?) {
            guard let payload else { return }
            pending = payload
            flush()
        }

        private func flush() {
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
