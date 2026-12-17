import AppKit
import Bonsplit

/// C12 observes Agora-owned runs. Explicit workspace removal tears down its
/// bound run. Session restoration and window shutdown only affect the view.
@MainActor
final class AgoraIntegration {
    private let primary: AgoraServiceConfiguration
    private var registries: [String: AgoraRegistryIntegration] = [:]
    private var timer: Timer?

    init(configuration: AgoraServiceConfiguration) { primary = configuration }

    func start(selectHomeWorkspace: Bool = true) {
        guard timer == nil else { return }
        let frontend = AgoraRegistryIntegration(configuration: primary, primary: true)
        registries[primary.stateDirectory.path] = frontend
        frontend.start(selectHomeWorkspace: selectHomeWorkspace)
        discover()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.discover() }
        }
    }

    private func discover() {
        for configuration in AgoraServiceConfiguration.discovered() where configuration.stateDirectory.path != primary.stateDirectory.path {
            let root = configuration.stateDirectory.path
            if let frontend = registries[root] {
                frontend.updateConfiguration(configuration)
            } else {
                let frontend = AgoraRegistryIntegration(configuration: configuration, primary: false)
                registries[root] = frontend
                frontend.start(selectHomeWorkspace: false)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for frontend in registries.values { frontend.stop() }
    }

    func isOrchestratorWorkspace(_ id: UUID) -> Bool {
        registries.values.contains { $0.orchestratorWorkspaces.contains(id) }
    }

    /// The CI of the thread in a workspace: "waiting" or "running".
    func threadCI(for workspace: UUID) -> String? {
        registries.values.lazy.compactMap { $0.threadCI[workspace] }.first
    }

    func databaseNodes(for group: UUID) -> [AgoraDatabaseNode] {
        registries.values.first { $0.groupID == group }?.databaseNodes ?? []
    }

    func toggleDatabase(_ id: String, group: UUID) {
        registries.values.first { $0.groupID == group }?.toggleDatabase(id)
    }

    func browserObserver(at url: URL?) -> AgoraObserverDescriptor? {
        guard let url, url.isFileURL else { return nil }
        for registry in registries.values {
            if let observer = AgoraObserverDescriptor.browserViewer(at: url, configuration: registry.configuration) {
                return observer
            }
        }
        return nil
    }

    func removalLabel(for workspace: Workspace) -> String? {
        guard let registry = registries.values.first(where: { $0.removalID(for: workspace) != nil }),
              let id = registry.removalID(for: workspace) else { return nil }
        return registry.configuration.displayName + " / " + id
    }

    func removalID(for workspace: Workspace) -> String? {
        registries.values.compactMap { $0.removalID(for: workspace) }.first
    }

    func removeRun(_ id: String, workspace: Workspace, completion: @escaping @MainActor () -> Void) {
        registries.values.first { $0.removalID(for: workspace) == id }?
            .removeRun(id, workspace: workspace, completion: completion)
    }
}

@MainActor
private final class AgoraRegistryIntegration {
    private struct Bindings: Codable {
        var group: UUID?
        var workspaces: [String: UUID] = [:]
    }
    private(set) var configuration: AgoraServiceConfiguration
    private let primary: Bool
    private let queue = DispatchQueue(label: "com.rococompute.c12.agora", qos: .utility)
    private var bindings: Bindings
    private var timer: Timer?
    private var watchFeed: Process?
    private var inFlight = false
    private var stopped = false
    var groupID: UUID? { bindings.group }
    private(set) var databaseNodes: [AgoraDatabaseNode] = []
    private var schemaRequests: [String: UUID] = [:]

    private func databasesChanged() {
        guard let owner = groupManager() else { return }
        NotificationCenter.default.post(name: .sidebarGraphAgoraDatabasesChanged, object: owner)
    }

    func toggleDatabase(_ id: String) {
        guard let index = databaseNodes.firstIndex(where: { $0.database.id == id }) else { return }
        databaseNodes[index].expanded.toggle()
        databaseNodes[index].error = nil
        schemaRequests.removeValue(forKey: id)
        databasesChanged()
        guard databaseNodes[index].expanded else { return }
        let token = UUID()
        schemaRequests[id] = token
        let database = databaseNodes[index].database
        let configuration = configuration
        queue.async { [weak self] in
            let result = Result { try AgoraServiceClient.tables(in: database, configuration: configuration) }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped, self.schemaRequests[id] == token,
                      let index = self.databaseNodes.firstIndex(where: { $0.database.id == id }) else { return }
                self.schemaRequests.removeValue(forKey: id)
                switch result {
                case .success(let tables): self.databaseNodes[index].tables = tables
                case .failure(let error): self.databaseNodes[index].error = error.localizedDescription
                }
                self.databasesChanged()
            }
        }
    }

    private var presentedGroup = false
    private var seen = Set<String>()
    private(set) var orchestratorWorkspaces = Set<UUID>()
    private(set) var threadCI: [UUID: String] = [:]
    private var marketLayoutGeneration: [UUID: Date] = [:]
    private var threadCreatedAt: [String: Date] = [:]
    private var removing = Set<String>()

    /// Only the registered workspace for a whole run can request teardown.
    /// Workspace names, working directories and user-opened plan files do not authorize it.
    func removalID(for workspace: Workspace) -> String? {
        guard let group = bindings.group, group == workspace.groupId else { return nil }
        return bindings.workspaces.first { key, value in
            guard value == workspace.id, key.hasPrefix("market/") else { return false }
            return AgoraObserverDescriptor.validID(String(key.dropFirst("market/".count)))
        }.map { String($0.key.dropFirst("market/".count)) }
    }

    func removeRun(_ id: String, workspace: Workspace, completion: @escaping @MainActor () -> Void) {
        guard removalID(for: workspace) == id, removing.insert(id).inserted else { return }
        let configuration = configuration
        queue.async {
            let result = Result {
                let snapshot = try AgoraServiceClient.snapshot(configuration: configuration)
                if let run = snapshot.runs.first(where: { $0.id == id }) {
                    try AgoraServiceClient.teardown(run: run, configuration: configuration)
                }
                let directory = configuration.stateDirectory.appendingPathComponent("runtime").appendingPathComponent(id)
                if FileManager.default.fileExists(atPath: directory.path) {
                    throw NSError(domain: "Agora", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Agora still has a runtime folder at " + directory.path
                    ])
                }
            }
            DispatchQueue.main.async {
                self.removing.remove(id)
                switch result {
                case .success:
                    let key = "market/" + id
                    self.bindings.workspaces = self.bindings.workspaces.filter { $0.key != key && !$0.key.hasPrefix(key + "/") }
                    self.seen = self.seen.filter { $0 != key && !$0.hasPrefix(key + "/") }
                    self.save()
                    completion()
                    self.refresh()
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "Could not remove Agora run “" + id + "”"
                    alert.informativeText = error.localizedDescription
                    if let window = workspace.owningWorkspaceManager?.window { alert.beginSheetModal(for: window) }
                    else { alert.runModal() }
                }
            }
        }
    }

    func updateConfiguration(_ value: AgoraServiceConfiguration) {
        if configuration.displayName != value.displayName, let owner = groupManager(), let id = bindings.group,
           owner.workspaceGroups.first(where: { $0.id == id })?.name == configuration.displayName {
            try? owner.renameWorkspaceGroup(id: id, name: value.displayName)
        }
        configuration = value
    }

    init(configuration: AgoraServiceConfiguration, primary: Bool) {
        self.primary = primary
        self.configuration = configuration
        bindings = UserDefaults.standard.data(forKey: configuration.bindingKey)
            .flatMap { try? JSONDecoder().decode(Bindings.self, from: $0) } ?? Bindings()
    }
    func start(selectHomeWorkspace: Bool = true) {
        guard timer == nil, !stopped else { return }
        if let owner = groupManager(), primary {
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
        if let watchFeed, watchFeed.isRunning { watchFeed.terminate() }
        watchFeed = nil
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
        let root = configuration.stateDirectory.path
        if let group = bindings.group, let owner = all.first(where: { manager in
            manager.workspaceGroups.contains { $0.id == group && ($0.agoraRegistryRoot == nil || $0.agoraRegistryRoot == root) }
        }) {
            owner.markAgoraGroup(group, root: configuration.stateDirectory.path); presentedGroup = true; return owner
        }
        // Native session descriptors are authoritative if the preferences
        // cache was lost or saved at a different instant from the session.
        if !presentedGroup {
            for owner in all {
                if let group = owner.workspaceGroups.first(where: { $0.agoraRegistryRoot == configuration.stateDirectory.path }) {
                    bindings.group = group.id
                    presentedGroup = true
                    save()
                    return owner
                }
                if let workspace = owner.workspaces.first(where: { workspace in
                    workspace.groupId != nil && workspace.panels.values.contains { panel in
                        (panel as? TerminalPanel)?.agoraObserver?.root == configuration.stateDirectory.path
                    }
                }), let group = workspace.groupId, owner.workspaceGroups.contains(where: { $0.id == group }) {
                    owner.markAgoraGroup(group, root: configuration.stateDirectory.path); bindings.group = group; presentedGroup = true; save(); return owner
                }
            }
        }
        // Respect a group deliberately removed during this launch.
        guard !presentedGroup, let owner = all.first else { return nil }
        do {
            let group = try owner.createWorkspaceGroup(name: configuration.displayName)
            owner.markAgoraGroup(group.id, root: configuration.stateDirectory.path); bindings.group = group.id; presentedGroup = true; save()
            return owner
        } catch { NSLog("Agora group: %@", String(describing: error)); return nil }
    }
    /// The mirror needs a live C12 ancestor for the protected graph socket.
    private func ensureWatchFeed() {
        guard watchFeed?.isRunning != true,
              let path = UserDefaults.standard.string(forKey: "agoraWatchFeedLauncher"),
              path.hasPrefix("/") else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        var env = configuration.environment()
        env["C11_SOCKET"] = TerminalController.shared.activeSocketPath(preferredPath: SocketControlSettings.socketPath())
        env["AGORA_WATCH_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            watchFeed = process
        } catch {
            NSLog("Agora watch feed: %@", error.localizedDescription)
        }
    }
    private func refresh() {
        guard !stopped, !inFlight else { return }
        if primary { ensureWatchFeed() }
        inFlight = true
        let configuration = configuration
        queue.async { [weak self] in
            let result = Result { try AgoraServiceClient.snapshot(configuration: configuration) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                guard !self.stopped else { return }
                switch result {
                case .success(let snapshot):
                    self.showAvailability(snapshot.service.running)
                    self.reconcile(snapshot)
                case .failure:
                    self.showAvailability(false)
                }
            }
        }
    }
    private func showAvailability(_ online: Bool) {
        guard let owner = groupManager(), let id = bindings.group else { return }
        owner.setAgoraGroupOffline(id, offline: !online)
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
        let retained = Dictionary(uniqueKeysWithValues: databaseNodes.map { ($0.database.id, $0) })
        let updated = (snapshot.databases ?? []).map { retained[$0.id] ?? AgoraDatabaseNode(database: $0) }
        if updated != databaseNodes {
            databaseNodes = updated
            let ids = Set(updated.map { $0.database.id })
            schemaRequests = schemaRequests.filter { ids.contains($0.key) }
            databasesChanged()
        }
        let all = managers
        let remoteParticipants = Set(snapshot.runs.flatMap { run in
            run.participants.filter { $0.remoteHost?.isEmpty == false }.map {
                AgoraObserverDescriptor(root: configuration.stateDirectory.path, market: run.id, participant: $0.name)
            }
        })
        let allRemote = AgoraGraphPlacement.shared.remoteParticipants.filter { $0.root != snapshot.root }.union(remoteParticipants)
        if allRemote != AgoraGraphPlacement.shared.remoteParticipants {
            AgoraGraphPlacement.shared.remoteParticipants = allRemote
        }
        let completedPlans = Set(snapshot.runs.filter { $0.isThread && $0.state.contains("finished") }
            .map { snapshot.planURL(for: $0).path })
        let allCompleted = AgoraGraphPlacement.shared.completedThreadPlans.filter {
            URL(fileURLWithPath: $0).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().path != snapshot.root
        }.union(completedPlans)
        if allCompleted != AgoraGraphPlacement.shared.completedThreadPlans {
            AgoraGraphPlacement.shared.completedThreadPlans = allCompleted
        }
        for view in snapshot.views {
            let key = view.observer.key
            let run = snapshot.runs.first { $0.id == view.observer.market }
            if let run, run.isThread {
                reconcileThread(run, plan: view.observer, planPath: snapshot.planURL(for: run).path, owner: owner, group: group)
                continue
            }
            let planPath = run.map { snapshot.planURL(for: $0).path }
            if let run, run.state.contains("finished"), let planPath {
                let workspaces = all.flatMap(\.workspaces)
                let viewerURLs = Set(run.participants.flatMap { participant in
                    (participant.browsers ?? []).compactMap { id -> URL? in
                        var descriptor = observer(run, participant, .browser)
                        descriptor.browserID = id
                        return descriptor.browserViewerURL(configuration: configuration)
                    }
                })
                let matchingObserver: (any Panel) -> Bool = { panel in
                    if let url = (panel as? BrowserPanel)?.currentURL {
                        return viewerURLs.contains(url)
                    }
                    guard let observer = (panel as? TerminalPanel)?.agoraObserver else { return false }
                    return observer.root == snapshot.root && observer.market == run.id
                }
                let hasPlan: (Workspace) -> Bool = { workspace in
                    workspace.panels.values.contains { ($0 as? MarkdownPanel)?.filePath == planPath }
                }
                let existing = workspaces.first { $0.id == bindings.workspaces[key] }
                    ?? workspaces.first(where: hasPlan)
                    ?? workspaces.first { $0.groupId == group && $0.panels.values.contains(where: matchingObserver) }
                guard existing != nil || !seen.contains(key) else { continue }
                let workspace = existing ?? owner.addWorkspace(select: false, autoWelcomeIfNeeded: false)
                let initial = existing == nil ? workspace.focusedTerminalPanel : nil
                if existing == nil {
                    workspace.setCustomTitle(view.title)
                    workspace.groupId = group
                }
                if !hasPlan(workspace) {
                    guard let pane = workspace.bonsplitController.allPaneIds.first,
                          workspace.newMarkdownPanel(inPane: pane, filePath: planPath, focus: false) != nil else { continue }
                }
                if let initial { _ = workspace.closePanel(initial.id, force: true) }
                for candidate in workspaces {
                    for panel in candidate.panels.values.filter(matchingObserver) {
                        _ = candidate.closePanel(panel.id, force: true)
                    }
                }
                marketLayoutGeneration.removeValue(forKey: workspace.id)
                bindings.workspaces[key] = workspace.id
                seen.insert(key)
                continue
            }
            if let existing = bindings.workspaces[key],
               let workspace = all.lazy.flatMap(\.workspaces).first(where: { $0.id == existing }) {
                setServiceTitles(in: workspace, observer: view.observer)
                if let run, let planPath { upgradeMarket(workspace, run: run, planPath: planPath) }
                seen.insert(key); continue
            }
            if let restored = all.lazy.flatMap(\.workspaces).first(where: { workspace in
                workspace.panels.values.contains { panel in
                    if let terminal = panel as? TerminalPanel, let observer = terminal.agoraObserver {
                        return observer == view.observer ||
                            (run != nil && observer.root == snapshot.root && observer.market == run?.id && observer.stream != nil)
                    }
                    return planPath != nil && (panel as? MarkdownPanel)?.filePath == planPath
                }
            }) {
                setServiceTitles(in: restored, observer: view.observer)
                if let run, let planPath { upgradeMarket(restored, run: run, planPath: planPath) }
                bindings.workspaces[key] = restored.id; seen.insert(key); save(); continue
            }
            // A user-closed view stays closed until the next app launch.
            let firstObserver = run?.participants.first.map {
                AgoraObserverDescriptor(root: snapshot.root, market: run?.id, participant: $0.name, stream: .agent)
            } ?? view.observer
            guard !seen.contains(key), let command = firstObserver.command(configuration: configuration) else { continue }
            let workspace = owner.addWorkspace(workingDirectory: configuration.executable.deletingLastPathComponent().path,
                                               initialTerminalCommand: command, select: false,
                                               eagerLoadTerminal: true, autoWelcomeIfNeeded: false)
            workspace.setCustomTitle(view.observer.market == nil ? String(localized: "agora.backend.title", defaultValue: "Agora backend") : view.title)
            workspace.groupId = group
            workspace.focusedTerminalPanel?.agoraObserver = firstObserver
            if let run, let planPath {
                configureMarket(workspace, run: run, planPath: planPath, firstAgentReady: true)
                marketLayoutGeneration[workspace.id] = marketGeneration(planPath)
            }
            setServiceTitles(in: workspace, observer: view.observer)
            bindings.workspaces[key] = workspace.id
            seen.insert(key)
            save()
            if view.observer.market != nil { marketsChanged(in: owner) }
        }
        orchestratorWorkspaces = Set(snapshot.runs.compactMap { run in
            run.orchestratorHost == nil ? nil : bindings.workspaces["market/" + run.id]
        })
        reconcileBuilds(snapshot)
        reconcileThreadCI(snapshot)
        reconcileBrowsers(snapshot)
        // Older versions made a workspace per participant. Retire only untouched
        // observer-only views, after the market's combined view exists. User
        // workspaces, added panels and the selected workspace are left alone.
        for manager in managers {
            for workspace in manager.workspaces where workspace.id != manager.selectedWorkspaceId && workspace.panels.count == 1 {
                guard let terminal = workspace.panels.values.first as? TerminalPanel,
                      let observer = terminal.agoraObserver, observer.root == snapshot.root,
                      let market = observer.market, let participant = observer.participant, observer.stream == nil,
                      workspace.groupId == bindings.group, workspace.customTitle == market + " / " + participant,
                      let combined = bindings.workspaces["market/" + market], combined != workspace.id,
                      managers.contains(where: { $0.workspaces.contains(where: { $0.id == combined }) }) else { continue }
                manager.closeWorkspace(workspace)
                bindings.workspaces.removeValue(forKey: observer.key)
            }
        }
        retireRemovedMarkets(snapshot, group: group)
        save()
    }

    private func reconcileThread(_ run: AgoraServiceSnapshot.Run, plan: AgoraObserverDescriptor,
                                 planPath: String, owner: WorkspaceManager, group: UUID) {
        guard let participant = run.participants.first else { return }
        let agent = observer(run, participant, .agent)
        let directory = configuration.stateDirectory.appendingPathComponent("runtime/" + run.id)
        let systemPrompt = directory.appendingPathComponent("SYSTEM.md").path
        let isChat = FileManager.default.fileExists(atPath: systemPrompt)
        let workspaces = managers.flatMap(\.workspaces)
        let existing = workspaces.first { $0.id == bindings.workspaces[plan.key] } ?? workspaces.first { ws in
            ws.groupId == group && ws.panels.values.contains { panel in
                let descriptor = (panel as? TerminalPanel)?.agoraObserver
                let path = (panel as? MarkdownPanel)?.filePath
                return descriptor == plan || descriptor == agent || path == planPath || (isChat && path == systemPrompt)
                    || (run.id == "gizmo" && (panel as? GizmoChatPanel)?.root == configuration.stateDirectory)
            }
        }
        // Teardown and recreation under the same ID can occur between polls.
        if let created = try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate,
           let previous = threadCreatedAt.updateValue(created, forKey: run.id), previous != created {
            seen.remove(agent.key)
            seen.remove(agent.key + "/rpc")
            if let existing {
                for panel in existing.panels.values.compactMap({ $0 as? TerminalPanel }) where panel.agoraObserver == agent {
                    _ = existing.closePanel(panel.id, force: true)
                }
            }
        }
        // The last chat terminal can exit before the next snapshot reports the stop.
        guard existing != nil || !seen.contains(plan.key) || (isChat && !removing.contains(run.id)) else { return }
        let workspace = existing ?? owner.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        let initial = existing == nil ? workspace.focusedTerminalPanel : nil
        if existing == nil {
            workspace.groupId = group
            workspace.setCustomTitle(run.workspaceTitle)
            marketsChanged(in: owner)
        }
        if run.orchestratorHost != nil, workspace.customTitle != run.workspaceTitle {
            workspace.setCustomTitle(run.workspaceTitle, recordRename: false)
        }
        bindings.workspaces[plan.key] = workspace.id
        seen.insert(plan.key)

        let terminals = workspace.panels.values.compactMap { $0 as? TerminalPanel }
        let agentPanel = terminals.first { $0.agoraObserver == agent }
        let transcript = participant.provider == "gremlin" ? agent : nil
        if let agentPanel, agentPanel.gremlinTranscriptObserver != transcript {
            agentPanel.gremlinTranscriptObserver = transcript
        }
        let review = terminals.first { $0.agoraObserver == plan }
        var markdown = workspace.panels.values.compactMap { $0 as? MarkdownPanel }.first { $0.filePath == planPath }
        let chat = workspace.panels.values.compactMap { $0 as? GizmoChatPanel }.first
        if run.id == "gizmo", ["pi","gremlin"].contains(participant.provider), run.showsThreadAgent,
           GizmoChatPanel.isRPC(in: configuration.stateDirectory) {
            if let chat {
                chat.connect()
            } else {
                guard existing == nil || !seen.contains(agent.key + "/rpc"),
                      let pane = agentPanel.flatMap({ workspace.paneId(forPanelId: $0.id) })
                        ?? workspace.bonsplitController.allPaneIds.first,
                      workspace.newGizmoPanel(inPane: pane, root: configuration.stateDirectory) != nil else { return }
            }
            let prompt = workspace.panels.values.compactMap { $0 as? MarkdownPanel }.first { $0.filePath == systemPrompt }
            for id in [agentPanel?.id, prompt?.id, markdown?.id, initial?.id, review?.id].compactMap({ $0 }) {
                _ = workspace.closePanel(id, force: true)
            }
            seen.insert(agent.key + "/rpc")
            seen.remove(agent.key)
            return
        }
        seen.remove(agent.key + "/rpc")
        if isChat {
            // A stopped chat shows its prompt until its terminal is available.
            let prompt = workspace.panels.values.compactMap { $0 as? MarkdownPanel }.first { $0.filePath == systemPrompt }
            guard let pane = workspace.bonsplitController.allPaneIds.first else { return }
            if run.showsThreadAgent {
                if agentPanel == nil {
                    guard existing == nil || !seen.contains(agent.key), let command = agent.command(configuration: configuration),
                          let panel = workspace.newTerminalSurface(inPane: pane, focus: false, initialCommand: command) else { return }
                    panel.agoraObserver = agent
                    panel.gremlinTranscriptObserver = transcript
                    workspace.setPanelCustomTitle(panelId: panel.id, title: participant.provider)
                }
                seen.insert(agent.key)
                if let prompt { _ = workspace.closePanel(prompt.id, force: true) }
            } else {
                if prompt == nil {
                    guard workspace.newMarkdownPanel(inPane: pane, filePath: systemPrompt, focus: false) != nil else { return }
                }
                if let agentPanel { _ = workspace.closePanel(agentPanel.id, force: true) }
                seen.remove(agent.key)
            }
            for panelID in [markdown?.id, initial?.id, review?.id, chat?.id].compactMap({ $0 }) {
                _ = workspace.closePanel(panelID, force: true)
            }
            return
        }
        if markdown == nil {
            if let placeholder = review ?? initial, let pane = workspace.paneId(forPanelId: placeholder.id) {
                markdown = workspace.newMarkdownPanel(inPane: pane, filePath: planPath, focus: false)
                if let markdown, let tab = workspace.bonsplitTabIdFromTabId(markdown.id) {
                    workspace.bonsplitController.selectTab(tab)
                }
            } else if let agentPanel {
                markdown = workspace.newMarkdownSplit(from: agentPanel.id, orientation: .horizontal,
                                                      insertFirst: true, filePath: planPath, focus: false)
            } else if let pane = workspace.bonsplitController.allPaneIds.first {
                markdown = workspace.newMarkdownPanel(inPane: pane, filePath: planPath, focus: false)
            }
        }
        guard let planPanel = markdown else { return }
        planPanel.recoverAvailableFile()
        if let initial { _ = workspace.closePanel(initial.id, force: true) }

        let reviewKey = plan.key + "/review"
        if run.hasPendingLandings == true {
            if let review {
                if !seen.contains(reviewKey) { workspace.setPanelCustomTitle(panelId: review.id, title: "Review landings") }
                seen.insert(reviewKey)
            } else if !seen.contains(reviewKey), let pane = workspace.paneId(forPanelId: planPanel.id),
                      let command = plan.command(configuration: configuration),
                      let panel = workspace.newTerminalSurface(inPane: pane, focus: false, initialCommand: command) {
                panel.agoraObserver = plan
                workspace.setPanelCustomTitle(panelId: panel.id, title: "Review landings")
                seen.insert(reviewKey)
            }
        } else {
            if let review { _ = workspace.closePanel(review.id, force: true) }
            seen.remove(reviewKey)
        }
        if !run.showsThreadAgent {
            if let agentPanel { _ = workspace.closePanel(agentPanel.id, force: true) }
            seen.remove(agent.key)
        } else if agentPanel != nil {
            seen.insert(agent.key)
        } else if !seen.contains(agent.key), let command = agent.command(configuration: configuration),
                  let panel = workspace.newTerminalSplit(from: planPanel.id, orientation: .horizontal,
                                                         focus: false, initialCommand: command) {
            panel.agoraObserver = agent
            panel.gremlinTranscriptObserver = transcript
            workspace.setPanelCustomTitle(panelId: panel.id, title: participant.provider)
            seen.insert(agent.key)
        }
    }

    private func reconcileBuilds(_ snapshot: AgoraServiceSnapshot) {
        let workspaces = managers.flatMap(\.workspaces)
        for run in snapshot.runs where !run.state.contains("finished") {
            guard let building = run.building else { continue }
            let descriptor = AgoraObserverDescriptor(root: snapshot.root, market: run.id, participant: nil, stream: .builds)
            if !building {
                for workspace in workspaces {
                    let ended = workspace.panels.values.filter { ($0 as? TerminalPanel)?.agoraObserver == descriptor }
                    for panel in ended { _ = workspace.closePanel(panel.id, force: true) }
                }
                seen.remove(descriptor.key)
                continue
            }
            guard !seen.contains(descriptor.key) else { continue }
            if workspaces.contains(where: { ws in ws.panels.values.contains { ($0 as? TerminalPanel)?.agoraObserver == descriptor } }) {
                seen.insert(descriptor.key)
                continue
            }
            guard let workspace = workspaces.first(where: { $0.id == bindings.workspaces["market/" + run.id] }),
                  let anchor = run.participants.reversed().compactMap({ participant in
                      workspace.panels.values.first { ($0 as? TerminalPanel)?.agoraObserver == self.observer(run, participant, .agent) }
                  }).first,
                  let command = descriptor.command(configuration: configuration),
                  let builds = workspace.newTerminalSplit(from: anchor.id, orientation: .vertical,
                                                          focus: false, initialCommand: command) else { continue }
            builds.agoraObserver = descriptor
            workspace.setPanelCustomTitle(panelId: builds.id, title: "Builds")
            seen.insert(descriptor.key)
        }
    }

    /// A thread's CI has no log to follow, so the sidebar graph shows it as a
    /// node of the thread's workspace, without a panel.
    private func reconcileThreadCI(_ snapshot: AgoraServiceSnapshot) {
        var current: [UUID: String] = [:]
        for run in snapshot.runs where run.isThread {
            guard let ci = run.ci, let workspace = bindings.workspaces["market/" + run.id] else { continue }
            current[workspace] = ci
        }
        guard current != threadCI else { return }
        threadCI = current
        for manager in managers {
            NotificationCenter.default.post(name: .sidebarGraphAgoraThreadCIChanged, object: manager)
        }
    }

    private func reconcileBrowsers(_ snapshot: AgoraServiceSnapshot) {
        let workspaces = managers.flatMap(\.workspaces)
        let threads = snapshot.runs.filter(\.isThread)
        threadCreatedAt = threadCreatedAt.filter { id, _ in threads.contains { $0.id == id } }
        let owners = Set(workspaces.flatMap { $0.panels.values.compactMap { $0.agoraPanelObserver } })
        let threadsByID = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
        // Start from open viewers too: a deleted session's ID and HTML may
        // both be absent from the replacement session's catalog.
        for workspace in workspaces {
            for browser in workspace.panels.values.compactMap({ $0 as? BrowserPanel }) {
                guard let viewer = AgoraObserverDescriptor.browserViewer(at: browser.currentURL, configuration: configuration),
                      let id = viewer.market, let run = threadsByID[id], let browserID = viewer.browserID else { continue }
                if run.showsThreadAgent, let participant = run.participants.first(where: { $0.name == viewer.participant }),
                   owners.contains(observer(run, participant, .agent)), participant.browsers?.contains(browserID) == true {
                    continue
                }
                _ = workspace.closePanel(browser.id, force: true)
                seen.remove(viewer.key)
            }
        }
        for run in snapshot.runs where run.isThread || !run.state.contains("finished") {
            guard let marketID = bindings.workspaces["market/" + run.id],
                  workspaces.contains(where: { $0.id == marketID }) else { continue }
            for participant in run.participants {
                let directory = configuration.stateDirectory.appendingPathComponent(
                    "runtime/\(run.id)/participants/\(participant.name)")
                // Agora recreates session.env before launching each durable VM.
                // The old browser may append shutdown telemetry after that.
                let sessionMarker = run.isThread
                    ? configuration.stateDirectory.appendingPathComponent("runtime/\(run.id)/token")
                    : directory.appendingPathComponent("durable/session.env")
                let sessionStart = try? sessionMarker
                    .resourceValues(forKeys: [.creationDateKey]).creationDate
                let stopped = Set(participant.stoppedBrowsers ?? [])
                for id in participant.browsers ?? [] {
                    var descriptor = observer(run, participant, .browser)
                    descriptor.browserID = id
                    guard let command = descriptor.command(configuration: configuration) else { continue }
                    let viewerURL = descriptor.browserViewerURL(configuration: configuration)
                    let previousSession = sessionStart.map { start in
                        let log = directory.appendingPathComponent("browsers/\(id).log")
                        guard let created = try? log.resourceValues(forKeys: [.creationDateKey]).creationDate else { return false }
                        return created < start
                    } ?? false
                    if stopped.contains(id) || previousSession || (run.isThread && !run.showsThreadAgent) {
                        for workspace in workspaces {
                            let stale = workspace.panels.values.filter { panel in
                                if (panel as? TerminalPanel)?.agoraObserver == descriptor { return true }
                                guard let viewerURL, let browser = panel as? BrowserPanel else { return false }
                                return browser.currentURL == viewerURL
                            }
                            for panel in stale { _ = workspace.closePanel(panel.id, force: true) }
                        }
                        continue
                    }
                    // A thread always provisions a viewer. Its log may arrive a refresh earlier.
                    guard !seen.contains(descriptor.key), !run.isThread || viewerURL != nil else { continue }
                    let agent = observer(run, participant, .agent)
                    if workspaces.contains(where: { workspace in
                        workspace.panels.values.contains { panel in
                            if let viewerURL { return (panel as? BrowserPanel)?.currentURL == viewerURL }
                            return (panel as? TerminalPanel)?.agoraObserver == descriptor
                        }
                    }) {
                        seen.insert(descriptor.key)
                        continue
                    }
                    for workspace in workspaces {
                        guard let owner = workspace.panels.values.first(where: { $0.agoraPanelObserver == agent }),
                              let pane = workspace.paneId(forPanelId: owner.id) else { continue }
                        let controller = workspace.bonsplitController
                        let selected = controller.selectedTab(inPane: pane)?.id
                        let focused = controller.focusedPaneId.flatMap { controller.selectedTab(inPane: $0)?.id }
                        let panelID: UUID
                        if let viewerURL {
                            guard let panel = workspace.newBrowserSurface(inPane: pane, url: viewerURL, focus: false) else { continue }
                            panelID = panel.id
                        } else {
                            guard let panel = workspace.newTerminalSurface(inPane: pane, focus: false, initialCommand: command) else { continue }
                            panel.agoraObserver = descriptor
                            panelID = panel.id
                        }
                        workspace.setPanelCustomTitle(panelId: panelID, title: (run.isThread ? participant.provider : participant.name) + " / Browser " + id.prefix(8))
                        if let selected, controller.selectedTab(inPane: pane)?.id != selected {
                            controller.selectTab(selected)
                            if let focused, focused != selected { controller.selectTab(focused) }
                        }
                        seen.insert(descriptor.key)
                        break
                    }
                }
            }
        }
    }

    /// A market Agora removed (`agora market teardown`) is gone from its
    /// catalog, and its workspace has nothing left to show: close it. That is
    /// the workspace bound to the market, or one in the Agora group whose
    /// panels are all the removed markets' observers and plan views (its
    /// observer tabs end on their own once the market is gone, leaving the
    /// plan). The service view, other state directories' views and user
    /// workspaces stay. A market created again under the same ID gets a new
    /// workspace.
    private func retireRemovedMarkets(_ snapshot: AgoraServiceSnapshot, group: UUID) {
        let live = Set(snapshot.runs.map(\.id))
        let runtime = URL(fileURLWithPath: snapshot.root).appendingPathComponent("runtime", isDirectory: true).path + "/"
        /// The market a panel shows, or nil for anything else.
        func market(of panel: any Panel) -> String? {
            if let observer = panel.agoraPanelObserver {
                return observer.root == snapshot.root ? observer.market : nil
            }
            if let path = (panel as? MarkdownPanel)?.filePath, path.hasPrefix(runtime), (path.hasSuffix("/plan.md") || path.hasSuffix("/PLAN.md")) {
                let id = String(path.dropFirst(runtime.count).dropLast("/plan.md".count))
                return AgoraObserverDescriptor.validID(id) ? id : nil
            }
            return nil
        }
        let bound = Dictionary(bindings.workspaces.compactMap { key, id -> (UUID, String)? in
            let parts = key.split(separator: "/")
            return parts.count == 2 && parts[0] == "market" ? (id, String(parts[1])) : nil
        }, uniquingKeysWith: { first, _ in first })
        for manager in managers {
            for workspace in manager.workspaces where workspace.groupId == group {
                let shown = workspace.panels.values.map { market(of: $0) }
                var markets = Set(shown.compactMap { $0 })
                if let id = bound[workspace.id] { markets.insert(id) }
                guard !markets.isEmpty, markets.isDisjoint(with: live),
                      bound[workspace.id] != nil || !shown.contains(where: { $0 == nil }) else { continue }
                manager.closeWorkspace(workspace)
                guard !manager.workspaces.contains(where: { $0.id == workspace.id }) else { continue }
                marketLayoutGeneration.removeValue(forKey: workspace.id)
                marketsChanged(in: manager)
                let gone = { (key: String) in markets.contains { key == "market/" + $0 || key.hasPrefix("market/" + $0 + "/") } }
                bindings.workspaces = bindings.workspaces.filter { !gone($0.key) && $0.value != workspace.id }
                seen = seen.filter { !gone($0) }
            }
        }
    }

    /// The window's sidebar graph fits itself again once it shows the change.
    /// Only markets Agora creates or tears down move the camera; restored
    /// views, the service view and user edits do not.
    private func marketsChanged(in manager: WorkspaceManager) {
        NotificationCenter.default.post(name: .sidebarGraphAgoraMarketsChanged, object: manager)
    }

    private func marketGeneration(_ planPath: String) -> Date? {
        let directory = URL(fileURLWithPath: planPath).deletingLastPathComponent()
        return try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    private func upgradeMarket(_ workspace: Workspace, run: AgoraServiceSnapshot.Run, planPath: String) {
        for case let terminal as TerminalPanel in workspace.panels.values {
            guard let descriptor = terminal.agoraObserver, descriptor.stream == .agent,
                  descriptor.root == configuration.stateDirectory.path, descriptor.market == run.id,
                  let participant = run.participants.first(where: { $0.name == descriptor.participant }) else { continue }
            let target = participant.provider == "gremlin" ? descriptor : nil
            if terminal.gremlinTranscriptObserver != target { terminal.gremlinTranscriptObserver = target }
        }
        // Refresh the old generated default once; explicit custom names survive.
        if (workspace.customTitle ?? workspace.title) == run.id, run.workspaceTitle != run.id {
            workspace.setCustomTitle(run.workspaceTitle, recordRename: false)
        }
        for case let terminal as TerminalPanel in workspace.panels.values {
            guard let observer = terminal.agoraObserver, observer.stream == .node,
                  observer.root == configuration.stateDirectory.path, observer.market == run.id,
                  let participant = observer.participant,
                  workspace.panelCustomTitles[terminal.id] == participant + " / Pantheon" else { continue }
            workspace.setPanelCustomTitle(panelId: terminal.id, title: participant + " / Market")
        }
        // A finished or torn-down market can leave its plan behind. If the same
        // ID starts again between polls, restore the participant layout once.
        if let generation = marketGeneration(planPath) {
            let plan = workspace.panels.values.compactMap { $0 as? MarkdownPanel }.first { $0.filePath == planPath }
            plan?.recoverAvailableFile()
            if marketLayoutGeneration[workspace.id] != generation {
                if workspace.panels.count == 1, let plan, let first = run.participants.first {
                    guard let command = observer(run, first, .agent).command(configuration: configuration),
                          let anchor = workspace.newTerminalSplit(from: plan.id, orientation: .horizontal,
                                                                 focus: false, initialCommand: command) else { return }
                    arrangeParticipants(in: workspace, run: run, anchor: anchor)
                    if let manager = workspace.owningWorkspaceManager { marketsChanged(in: manager) }
                }
                marketLayoutGeneration[workspace.id] = generation
            }
        }
        // Native panel descriptors survive even when the preference cache did
        // not. A user's closed tabs and rearranged splits are not rebuilt on polls.
        let legacy = AgoraObserverDescriptor(root: configuration.stateDirectory.path, market: run.id, participant: nil)
        guard workspace.panels.count == 1,
              let terminal = workspace.panels.values.first as? TerminalPanel,
              terminal.agoraObserver == legacy else { return }
        configureMarket(workspace, run: run, planPath: planPath, firstAgentReady: false)
    }

    private func configureMarket(_ workspace: Workspace, run: AgoraServiceSnapshot.Run, planPath: String, firstAgentReady: Bool) {
        guard var anchor = workspace.panels.values.compactMap({ $0 as? TerminalPanel }).first,
              let first = run.participants.first else { return }
        if !firstAgentReady {
            guard let pane = workspace.paneId(forPanelId: anchor.id),
                  let command = observer(run, first, .agent).command(configuration: configuration),
                  let replacement = workspace.newTerminalSurface(inPane: pane, focus: false, initialCommand: command) else { return }
            let previous = anchor
            anchor = replacement
            _ = workspace.closePanel(previous.id, force: true)
        }
        guard workspace.newMarkdownSplit(from: anchor.id, orientation: .horizontal,
                                         insertFirst: true, filePath: planPath, focus: false) != nil else { return }
        arrangeParticipants(in: workspace, run: run, anchor: anchor)
    }

    private func observer(_ run: AgoraServiceSnapshot.Run, _ participant: AgoraServiceSnapshot.Participant,
                          _ stream: AgoraObserverDescriptor.Stream) -> AgoraObserverDescriptor {
        .init(root: configuration.stateDirectory.path, market: run.id, participant: participant.name, stream: stream,
              thread: run.isThread && stream != .browser ? true : nil)
    }

    private func arrangeParticipants(in workspace: Workspace, run: AgoraServiceSnapshot.Run, anchor: TerminalPanel) {
        // Match market-cmux's layout_plan: fill the top row left to right,
        // then split below each corresponding top cell for the bottom row.
        let columns = (run.participants.count + 1) / 2
        var tops = [TerminalPanel]()
        for (index, participant) in run.participants.enumerated() {
            let agent: TerminalPanel
            if index == 0 { agent = anchor }
            else {
                let source = index < columns ? tops.last! : tops[index - columns]
                guard let command = observer(run, participant, .agent).command(configuration: configuration),
                      let panel = workspace.newTerminalSplit(from: source.id,
                          orientation: index < columns ? .horizontal : .vertical,
                          focus: false, initialCommand: command) else { return }
                agent = panel
            }
            if index < columns { tops.append(agent) }
            agent.agoraObserver = observer(run, participant, .agent)
            if participant.provider == "gremlin" { agent.gremlinTranscriptObserver = agent.agoraObserver }
            workspace.setPanelCustomTitle(panelId: agent.id, title: participant.name)
            guard let pane = workspace.paneId(forPanelId: agent.id),
                  let command = observer(run, participant, .node).command(configuration: configuration),
                  let node = workspace.newTerminalSurface(inPane: pane, focus: false, initialCommand: command) else { return }
            node.agoraObserver = observer(run, participant, .node)
            workspace.setPanelCustomTitle(panelId: node.id, title: participant.name + " / Market")
            if let tab = workspace.bonsplitTabIdFromTabId(agent.id) { workspace.bonsplitController.selectTab(tab) }
        }
        if let tab = workspace.bonsplitTabIdFromTabId(anchor.id) { workspace.bonsplitController.selectTab(tab) }
    }
}
