import Foundation

@main
struct AgoraClientChecks {
    static func main() throws {
        var passed = 0
        func check(_ name: String, _ value: @autoclosure () -> Bool) {
            precondition(value(), name); passed += 1; print("ok \(name)")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("c12-agora-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("agora's client")
        let state = root.appendingPathComponent("state")
        let config = AgoraServiceConfiguration(executable: executable, stateDirectory: state)
        check("Finder-launched services can resolve Homebrew tools", config.environment(["PATH":"/usr/bin:/bin"])["PATH"]!.hasPrefix("/opt/homebrew/bin:"))
        check("explicit developer tool paths are preserved", config.environment(["PATH":"/custom/bin:/bin"])["PATH"] == "/custom/bin:/bin")
        check("launch override selects the service tool path", config.environment(["C12_AGORA_PATH":"/selected/bin"])["PATH"] == "/selected/bin")
        check("C11 does not automatically start Agora", AgoraServiceConfiguration.resolve(environment: [:], bundleID: "com.stage11.c11", home: root) == nil)
        check("C12 starts integration by default", AgoraServiceConfiguration.resolve(environment: [:], bundleID: "com.stage11.c11.c12", home: root) != nil)
        check("launch override can disable integration", AgoraServiceConfiguration.resolve(environment: ["C12_AGORA_ENABLED":"0"], bundleID: "com.stage11.c11.c12", home: root) == nil)
        let value: [String: Any] = ["version":1, "root":state.path, "service":["running":true],
                                  "runs":[["id":"calc", "state":["stopped"], "participants":[["name":"codex-1","provider":"codex"],["name":"pi-1","provider":"pi"]]]]]
        let data = try JSONSerialization.data(withJSONObject: value)
        let snapshot = try AgoraServiceSnapshot.decode(data, configuration: config)
        check("a retained market has one workspace rather than a workspace per participant", snapshot.views.count == 2)
        let dated = AgoraServiceSnapshot(version: 1, root: state.path, service: snapshot.service, runs: [
            .init(id: "calc-20261120-151500", state: ["stopped"], participants: []),
            .init(id: "calc-20261121-151500", state: ["stopped"], participants: []),
            .init(id: "bitcoin-wallet-ui-20261120", state: ["stopped"], participants: []),
        ])
        check("numeric suffixes are removed from initial workspace titles", dated.views.dropFirst().map(\.title) == ["calc", "calc", "bitcoin-wallet-ui"])
        check("matching display titles retain distinct market identities", Set(dated.views.map(\.observer.key)).count == dated.views.count && dated.views[1].observer.market == "calc-20261120-151500")
        check("shorter workspace names preserve full runtime paths", dated.planURL(for: dated.runs[0]).path.hasSuffix("/runtime/calc-20261120-151500/plan.md"))
        check("market IDs without numbers keep their title", snapshot.views.last!.title == "calc")
        check("market plan has a stable native Markdown path", snapshot.planURL(for: snapshot.runs[0]).path == state.appendingPathComponent("runtime/calc/plan.md").path)
        check("view keys are stable across decoding", snapshot.views.map(\.observer.key) == (try! AgoraServiceSnapshot.decode(data, configuration: config)).views.map(\.observer.key))
        check("viewing stopped runs does not produce a start command", snapshot.views.allSatisfy { !($0.observer.command(configuration: config) ?? "").contains("'start'") })
        var threadCatalog = value
        let member = ["name": "claude", "provider": "claude"]
        threadCatalog["runs"] = [["id": "thread-123", "kind": "thread", "state": ["running"], "participants": [member], "hasPendingLandings": true]]
        let threads = try AgoraServiceSnapshot.decode(JSONSerialization.data(withJSONObject: threadCatalog), configuration: config)
        let threadPlan = threads.views[1].observer
        let threadAgent = AgoraObserverDescriptor(root: state.path, market: "thread-123", participant: "claude", stream: .agent, thread: true)
        check("thread workspace uses the live Markdown file", threads.planURL(for: threads.runs[0]).lastPathComponent == "PLAN.md")
        check("discovering pending landings enables the review tab", threads.runs[0].hasPendingLandings == true)
        check("thread review opens the interactive landing panel", threadPlan.command(configuration: config) == config.command(["thread", "panel", "thread-123"]))
        check("a running thread has a writable agent pane", threads.runs[0].showsThreadAgent && threadAgent.command(configuration: config) == config.command(["thread", "attach", "thread-123"]))
        for state in ["stopped", "finished"] {
            threadCatalog["runs"] = [["id": "thread-123", "kind": "thread", "state": [state], "participants": [member]]]
            let ended = try AgoraServiceSnapshot.decode(JSONSerialization.data(withJSONObject: threadCatalog), configuration: config)
            check("the " + state + " thread retains its plan and retires its agent", ended.views[1].observer == threadPlan && !ended.runs[0].showsThreadAgent)
        }
        check("restoring the writable terminal preserves its thread identity", try! JSONDecoder().decode(AgoraObserverDescriptor.self, from: JSONEncoder().encode(threadAgent)) == threadAgent)
        check("a thread cannot restore a Market node", AgoraObserverDescriptor(root: state.path, market: "thread-123", participant: "claude", stream: .node, thread: true).command(configuration: config) == nil)
        let descriptor = snapshot.views.last!.observer
        check("observer descriptors survive session serialization", try! JSONDecoder().decode(AgoraObserverDescriptor.self, from: JSONEncoder().encode(descriptor)) == descriptor)
        check("observer refuses another registry", descriptor.command(configuration: .init(executable: executable, stateDirectory: root)) == nil)
        check("observer rejects traversal IDs", AgoraObserverDescriptor(root: state.path, market: "../escape", participant: nil).command(configuration: config) == nil)
        check("observer rejects malformed root observer", AgoraObserverDescriptor(root: state.path, market: nil, participant: "agent").command(configuration: config) == nil)
        let agent = AgoraObserverDescriptor(root: state.path, market: "calc", participant: "codex-1", stream: .agent)
        let node = AgoraObserverDescriptor(root: state.path, market: "calc", participant: "codex-1", stream: .node)
        check("agent and coordinator tabs have distinct stable identities", agent.key != node.key)
        check("agent tab follows only the coding-agent stream", agent.command(configuration: config)!.contains("'--agent'"))
        check("Market tab follows only the coordinator stream", node.command(configuration: config)!.contains("'--node'"))
        check("stream selection survives native restoration", try! JSONDecoder().decode(AgoraObserverDescriptor.self, from: JSONEncoder().encode(node)) == node)
        let browserID = String(repeating: "a", count: 32)
        var browser = AgoraObserverDescriptor(root: state.path, market: "calc", participant: "codex-1", stream: .browser, browserID: browserID)
        check("browser observer reads its own telemetry", browser.command(configuration: config)!.hasSuffix("/calc/participants/codex-1/browsers/\(browserID).log'"))
        check("browser identity survives restore", try! JSONDecoder().decode(AgoraObserverDescriptor.self, from: JSONEncoder().encode(browser)) == browser)
        let viewer = state.appendingPathComponent("runtime/calc/participants/codex-1/browsers/\(browserID).html")
        check("older browser sessions have telemetry only", browser.browserViewerURL(configuration: config) == nil)
        try FileManager.default.createDirectory(at: viewer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: viewer)
        check("viewer belongs to this participant and session", browser.browserViewerURL(configuration: config) == viewer)
        check("native graph viewer resolves its owner", AgoraObserverDescriptor.browserViewer(at: viewer, configuration: config) == browser)
        check("unrelated pages have no Agora browser owner", AgoraObserverDescriptor.browserViewer(at: viewer.deletingLastPathComponent().appendingPathComponent("page.html"), configuration: config) == nil)
        browser.browserID = "../escape"
        check("browser viewer rejects traversal", browser.browserViewerURL(configuration: config) == nil)
        check("browser observer rejects traversal", browser.command(configuration: config) == nil)
        let legacy = Data("{\"root\":\"\(state.path)\",\"market\":\"calc\",\"participant\":\"codex-1\"}".utf8)
        check("legacy observer descriptors still decode", try! JSONDecoder().decode(AgoraObserverDescriptor.self, from: legacy).stream == nil)
        let builds = AgoraObserverDescriptor(root: state.path, market: "calc", participant: nil, stream: .builds)
        check("build observer belongs to the market", builds.key == "market/calc/builds" && builds.command(configuration: config) == config.command(["market", "watch-builds", "calc"]))
        check("a participant cannot own the market build observer", AgoraObserverDescriptor(root: state.path, market: "calc", participant: "alpha", stream: .builds).command(configuration: config) == nil)
        check("a node stream requires a participant", AgoraObserverDescriptor(root: state.path, market: "calc", participant: nil, stream: .node).command(configuration: config) == nil)
        var bad = value; bad["version"] = 2
        check("unknown catalog versions are rejected", (try? AgoraServiceSnapshot.decode(JSONSerialization.data(withJSONObject: bad), configuration: config)) == nil)
        bad = value; bad["root"] = root.path
        check("catalog identity must match the requested registry", (try? AgoraServiceSnapshot.decode(JSONSerialization.data(withJSONObject: bad), configuration: config)) == nil)
        var catalog = value
        let database = ["name": "notes", "id": state.path + "/databases/notes"]
        catalog["databases"] = [database]
        let withDatabase = try AgoraServiceSnapshot.decode(JSONSerialization.data(withJSONObject: catalog), configuration: config)
        check("database identity is scoped to its registry", withDatabase.databases?.first?.id == database["id"])
        catalog["databases"] = [["name": "notes", "id": root.path + "/other/databases/notes"]]
        check("cross-registry database identities are rejected",
              (try? AgoraServiceSnapshot.decode(JSONSerialization.data(withJSONObject: catalog), configuration: config)) == nil)
        let encoded = String(data: data, encoding: .utf8)!
        let script = "#!/bin/sh\nprintf '%s\\n' " + AgoraServiceConfiguration.quote(encoded) + "\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700], ofItemAtPath: executable.path)
        let records = root.appendingPathComponent("records")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        setenv("AGORA_DISCOVERY_DIR", records.path, 1)
        setenv("C12_AGORA_ENABLED", "1", 1)
        let other = AgoraServiceConfiguration(executable: executable, stateDirectory: root.appendingPathComponent("other"))
        for registry in [config, other] {
            let id = String(registry.bindingKey.dropFirst("c12.agora.bindings.".count))
            let record: [String: Any] = ["version": 1, "id": id, "name": "studio",
                                         "root": registry.stateDirectory.path, "executable": executable.path]
            try JSONSerialization.data(withJSONObject: record).write(to: records.appendingPathComponent(id + ".json"))
        }
        let known = AgoraServiceConfiguration.discovered()
        check("discovery preserves two identities with the same display name", Set(known.map(\.bindingKey)).count == 2)
        for registry in known {
            let binding = AgoraObserverDescriptor(root: registry.stateDirectory.path, market: "research", participant: "sh", stream: .agent, thread: true)
            check("restored research targets its registry", binding.command(configuration: AgoraServiceConfiguration.forObserver(root: binding.root)) ==
                  registry.command(["thread", "attach", "research"]))
        }
        try FileManager.default.createDirectory(at: state.appendingPathComponent("irmin"), withIntermediateDirectories: true)
        let acquired = try AgoraServiceClient.snapshot(configuration: config)
        check("client executes the local JSON control interface", acquired.runs.count == 1 && acquired.service.running)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", config.command(["service", "snapshot", "--json"])]
        let output = Pipe(); process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        check("observer quoting safely handles apostrophes in paths", process.terminationStatus == 0 && (try? AgoraServiceSnapshot.decode(bytes, configuration: config)) != nil)
        print("PASS \(passed) Agora client checks")
    }
}
