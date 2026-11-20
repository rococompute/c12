import AppKit

/// C12 is a view of Agora-owned runs. Neither UI restore nor closing a view
/// starts/stops a market or changes its participants' lifecycle.
@MainActor
final class AgoraIntegration {
    private struct Bindings: Codable {
        var group: UUID?
        var workspaces: [String: UUID] = [:]
    }
    private let configuration: AgoraServiceConfiguration
    private let queue = DispatchQueue(label: "com.rococompute.c12.agora", qos: .utility)
    private var bindings: Bindings
    private var timer: Timer?
    private var inFlight = false
    private var didEnsure = false
    private var stopped = false
    private var presentedGroup = false
    private var seen = Set<String>()

    init(configuration: AgoraServiceConfiguration) {
        self.configuration = configuration
        bindings = UserDefaults.standard.data(forKey: configuration.bindingKey)
            .flatMap { try? JSONDecoder().decode(Bindings.self, from: $0) } ?? Bindings()
    }
    func start(selectHomeWorkspace: Bool = true) {
        guard timer == nil, !stopped else { return }
        if let owner = groupManager() {
            prepareHomeWorkspace(in: owner, select: selectHomeWorkspace)
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    func stop() {
        stopped = true
        timer?.invalidate(); timer = nil
        // The service and its workers deliberately outlive this frontend.
    }
    private var managers: [WorkspaceManager] {
        guard let app = AppDelegate.shared else { return [] }
        return app.listMainWindowSummaries().sorted { $0.windowId.uuidString < $1.windowId.uuidString }
            .compactMap { app.workspaceManagerFor(windowId: $0.windowId) }
    }
    private func save() {
        if let data = try? JSONEncoder().encode(bindings) { UserDefaults.standard.set(data, forKey: configuration.bindingKey) }
    }
    private func prepareHomeWorkspace(in manager: WorkspaceManager, select: Bool) {
        let home = NSHomeDirectory()
        // Reuse the initial terminal or its restored workspace. Older sessions
        // containing only Agora views get a home terminal once, not on each poll.
        let workspace = manager.workspaces.first { workspace in
            guard workspace.groupId == nil, !workspace.isRemoteWorkspace,
                  let terminal = workspace.focusedTerminalPanel,
                  terminal.agoraObserver == nil else { return false }
            return workspace.rootDirectory == home || workspace.currentDirectory == home
        } ?? manager.addWorkspace(workingDirectory: home, select: false,
                                   eagerLoadTerminal: true, autoWelcomeIfNeeded: false)
        workspace.groupId = nil
        if select { manager.selectWorkspace(workspace, cause: "restore") }
    }
    private func groupManager() -> WorkspaceManager? {
        let all = managers
        if let group = bindings.group, let owner = all.first(where: { $0.workspaceGroups.contains { $0.id == group } }) {
            try? owner.setWorkspaceGroupBottomAnchored(id: group)
            presentedGroup = true; return owner
        }
        // Native session descriptors are authoritative if the preferences
        // cache was lost or saved at a different instant from the session.
        if !presentedGroup {
            for owner in all {
                if let workspace = owner.workspaces.first(where: { workspace in
                    workspace.groupId != nil && workspace.panels.values.contains { panel in
                        (panel as? TerminalPanel)?.agoraObserver?.root == configuration.stateDirectory.path
                    }
                }), let group = workspace.groupId, owner.workspaceGroups.contains(where: { $0.id == group }) {
                    try? owner.setWorkspaceGroupBottomAnchored(id: group)
                    bindings.group = group; presentedGroup = true; save(); return owner
                }
            }
        }
        // Respect a group deliberately removed during this launch.
        guard !presentedGroup, let owner = all.first else { return nil }
        do {
            let group = try owner.createWorkspaceGroup(name: String(localized: "agora.group.name", defaultValue: "Agora"))
            try owner.setWorkspaceGroupBottomAnchored(id: group.id)
            bindings.group = group.id; presentedGroup = true; save()
            return owner
        } catch { NSLog("Agora group: %@", String(describing: error)); return nil }
    }
    private func refresh() {
        guard !stopped, !inFlight else { return }
        inFlight = true
        let ensure = !didEnsure
        let configuration = configuration
        queue.async { [weak self] in
            let result = Result { try AgoraServiceClient.snapshot(configuration: configuration, ensure: ensure) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                guard !self.stopped else { return }
                switch result {
                case .success(let snapshot): self.didEnsure = true; self.reconcile(snapshot)
                case .failure(let error): NSLog("Agora service: %@", String(describing: error))
                }
            }
        }
    }
    private func setServiceTitles(in workspace: Workspace, observer: AgoraObserverDescriptor) {
        guard observer.market == nil, observer.participant == nil,
              workspace.panels.values.contains(where: { ($0 as? TerminalPanel)?.agoraObserver == observer }) else { return }
        if workspace.customTitle == nil || workspace.customTitle == String(localized: "agora.group.name", defaultValue: "Agora") {
            workspace.setCustomTitle(String(localized: "agora.backend.title", defaultValue: "Agora backend"), recordRename: false)
        }
        for panel in workspace.panels.values {
            guard let terminal = panel as? TerminalPanel, terminal.agoraObserver == observer,
                  workspace.panelCustomTitles[panel.id] == nil else { continue }
            workspace.setPanelCustomTitle(panelId: panel.id,
                                          title: String(localized: "agora.service.title", defaultValue: "Agora service"))
        }
    }
    private func reconcile(_ snapshot: AgoraServiceSnapshot) {
        guard let owner = groupManager(), let group = bindings.group else { return }
        let all = managers
        for view in snapshot.views {
            let key = view.observer.key
            if let existing = bindings.workspaces[key],
               let workspace = all.lazy.flatMap(\.workspaces).first(where: { $0.id == existing }) {
                setServiceTitles(in: workspace, observer: view.observer)
                seen.insert(key); continue
            }
            if let restored = all.lazy.flatMap(\.workspaces).first(where: { workspace in
                workspace.panels.values.contains { ($0 as? TerminalPanel)?.agoraObserver == view.observer }
            }) {
                setServiceTitles(in: restored, observer: view.observer)
                bindings.workspaces[key] = restored.id; seen.insert(key); save(); continue
            }
            // A user-closed view stays closed until the next app launch.
            guard !seen.contains(key), let command = view.observer.command(configuration: configuration) else { continue }
            let workspace = owner.addWorkspace(workingDirectory: configuration.executable.deletingLastPathComponent().path,
                                               initialTerminalCommand: command, select: false,
                                               eagerLoadTerminal: true, autoWelcomeIfNeeded: false)
            workspace.setCustomTitle(view.observer.market == nil ? String(localized: "agora.backend.title", defaultValue: "Agora backend") : view.title)
            workspace.groupId = group
            workspace.focusedTerminalPanel?.agoraObserver = view.observer
            setServiceTitles(in: workspace, observer: view.observer)
            bindings.workspaces[key] = workspace.id
            seen.insert(key)
            save()
        }
    }
}
