import AppKit
import CryptoKit
import SQLite3
import SwiftUI
import WebKit

/// The host socket only exists while this registry's leased Gizmo VM has Pi in RPC mode.
@MainActor
final class GizmoChatPanel: Panel {
    struct Activity: Identifiable {
        let id = UUID()
        let author: String
        let text: String
        var literal = false
    }

    struct Turn {
        var user: String?
        var userLabel: String?
        var activity: [Activity] = []
        var reply: String?
        var started: Double?
        var ended: Double?

        var elapsed: String? {
            guard let started, let ended else { return nil }
            let seconds = Int(max(0, (ended - started) / 1000).rounded(.down))
            if seconds < 60 { return "\(seconds)s" }
            if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
            return "\(seconds / 3600)h \(seconds / 60 % 60)m \(seconds % 60)s"
        }

        static func append(_ message: [String: Any], to turns: inout [Turn]) {
            guard let role = message["role"] as? String,
                  ["user", "assistant", "toolResult"].contains(role) else { return }
            let timestamp = message["timestamp"] as? Double
            let blocks = message["content"] as? [[String: Any]] ?? []
            let text = message["content"] as? String ?? blocks.compactMap { block in
                block["type"] as? String == "text" ? block["text"] as? String : nil
            }.joined(separator: "\n")
            if role == "user" {
                // The watch bridge prepends this marker so Pi can recognize dictation.
                let watchPrefix = "🎙 "
                let transcript = text.hasPrefix(watchPrefix) ? String(text.dropFirst(watchPrefix.count)) : text
                turns.append(Turn(user: transcript, started: timestamp))
                return
            }
            if turns.isEmpty { turns.append(Turn(started: timestamp)) }
            let i = turns.count - 1
            if let timestamp {
                turns[i].ended = max(turns[i].ended ?? timestamp, timestamp + (message["durationMs"] as? Double ?? 0))
            }
            if role == "toolResult" {
                if !text.isEmpty {
                    turns[i].activity.append(Activity(author: (message["toolName"] as? String).map { "\($0) output" } ?? "Tool output", text: text, literal: true))
                }
                return
            }
            let hasToolCall = blocks.contains { $0["type"] as? String == "toolCall" }
            let shellStep = message["stopReason"] as? String == "toolUse" && !hasToolCall
            var answer: [String] = []
            for block in blocks {
                switch block["type"] as? String {
                case "toolCall":
                    let name = block["name"] as? String ?? "Tool"
                    let arguments = block["arguments"] as? [String: Any] ?? [:]
                    let encoded = try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys])
                    let body = arguments["command"] as? String ?? encoded.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    turns[i].activity.append(Activity(author: "\(name)(...)", text: body, literal: true))
                case "text":
                    guard let part = block["text"] as? String, !part.isEmpty else { continue }
                    var commentary = false
                    if let signature = block["textSignature"] as? String,
                       let fields = (try? JSONSerialization.jsonObject(with: Data(signature.utf8))) as? [String: Any] {
                        commentary = fields["phase"] as? String == "commentary"
                    }
                    if shellStep { turns[i].activity.append(Activity(author: "run_bash(...)", text: part, literal: true)) }
                    else if hasToolCall || commentary { turns[i].activity.append(Activity(author: "Gizmo", text: part)) }
                    else { answer.append(part) }
                default: break
                }
            }
            if blocks.isEmpty && !text.isEmpty {
                if shellStep { turns[i].activity.append(Activity(author: "run_bash(...)", text: text, literal: true)) }
                else { answer.append(text) }
            }
            if !answer.isEmpty {
                // A later assistant step in the same user turn supersedes this reply.
                if let previous = turns[i].reply { turns[i].activity.append(Activity(author: "Gizmo", text: previous)) }
                turns[i].reply = answer.joined(separator: "\n")
            }
        }
    }

    let id: UUID
    let createdAt: Date?
    let root: URL
    let panelType = PanelType.gizmo
    let displayTitle = "Gizmo"
    var displayIcon: String? { "bubble.left" }

    private(set) var historyRevision = 0
    private(set) var historyReload = 0
    @Published private(set) var history: [Turn] = [] { didSet { historyRevision &+= 1 } }
    @Published private(set) var partial = ""
    @Published private(set) var status = "Connecting…"
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    @Published private(set) var focusRequest = 0
    @Published var draft = ""
    /// Bumped for each focus flash; the panel border plays it, as for terminals.
    @Published private(set) var focusFlashToken = 0

    private let observedThread: String?
    private var process: Process?
    private var input: FileHandle?
    private var attempt = UUID()
    private var retry: Task<Void, Never>?
    private var closed = false
    private var submitted: String?
    private let writes = DispatchQueue(label: "c12.gizmo.write")

    init(root: URL, id: UUID = UUID(), createdAt: Date? = Date(), observedThread: String? = nil) {
        self.observedThread = observedThread
        self.root = root
        self.id = id
        self.createdAt = createdAt
    }

    static func isRPC(in root: URL) -> Bool {
        struct ThreadState: Decodable {
            let id: String, agent: String, state: String
            let orchestrator: Bool, rpc: Bool?
            let orchestratorHost: String?
            let createdAt: Double?
        }
        struct Lease: Decodable { let thread: String; let generation: Double? }
        let path = root.appendingPathComponent("runtime/gizmo/thread.json")
        guard let data = try? Data(contentsOf: path),
              let thread = try? JSONDecoder().decode(ThreadState.self, from: data),
              thread.id == "gizmo", ["pi","gremlin","mini-soma-agent"].contains(thread.agent), thread.orchestrator,
              thread.rpc == true, thread.state == "running" else { return false }
        let host = thread.orchestratorHost ?? "local"
        let digest = SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
        let leaseFile = root.appendingPathComponent(host == "local" ? "group/orchestrator.json" : "group/orchestrators/" + digest + ".json")
        guard let bytes = try? Data(contentsOf: leaseFile),
              let lease = try? JSONDecoder().decode(Lease.self, from: bytes) else { return false }
        return lease.thread == thread.id && (lease.generation == nil || lease.generation == thread.createdAt)
    }

    func connect() {
        guard !closed, process == nil else { return }
        if let observedThread {
            guard Self.isGremlinRPC(root: root, thread: observedThread) else { return }
        } else if !Self.isRPC(in: root) { return }
        let token = UUID()
        attempt = token
        let child = Process(), outgoing = Pipe(), incoming = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        // A short relative socket path also works under long registry paths.
        child.currentDirectoryURL = root.appendingPathComponent("runtime/" + (observedThread ?? "gizmo"))
        child.arguments = ["-U", "gizmo-rpc.sock"]
        child.standardInput = outgoing
        child.standardOutput = incoming
        child.standardError = FileHandle.nullDevice
        // A relay disconnect may race a queued write. Report EPIPE to the view.
        guard fcntl(outgoing.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            disconnected(token)
            return
        }
        do {
            try child.run()
        } catch {
            disconnected(token)
            return
        }
        process = child
        input = outgoing.fileHandleForWriting
        let output = incoming.fileHandleForReading
        Task.detached(priority: .utility) { [weak self] in
            var buffer = Data()
            while true {
                let chunk = output.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    await self?.receive(line, token: token)
                }
                if buffer.count > 64 * 1024 * 1024 { break }
            }
            await self?.disconnected(token)
        }
        write(["type": "get_messages", "id": "history"])
        write(["type": "get_state", "id": "state"])
    }

    static func isGremlinRPC(root: URL, thread: String) -> Bool {
        struct State: Decodable { let agent, id, state: String; let rpc: Bool? }
        guard AgoraObserverDescriptor.validID(thread),
              let bytes = try? Data(contentsOf: root.appendingPathComponent("runtime/\(thread)/thread.json")),
              let state = try? JSONDecoder().decode(State.self, from: bytes) else { return false }
        return state.id == thread && state.state == "running" && state.rpc == true &&
            ["gremlin", "mini-soma-agent"].contains(state.agent)
    }

    private func write(_ record: [String: String]) {
        guard let input, var data = try? JSONEncoder().encode(record) else { return }
        data.append(10)
        let token = attempt, bytes = data
        writes.async { [weak self] in
            do { try input.write(contentsOf: bytes) }
            catch { Task { @MainActor in self?.disconnected(token) } }
        }
    }

    func send() {
        guard ready, submitted == nil, (!busy || observedThread != nil), !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let record = ["type": "prompt", "message": draft, "id": "send"]
        guard let bytes = try? JSONEncoder().encode(record), bytes.count <= 256 * 1024 else {
            status = "Message exceeds the relay’s 256 KiB limit."
            return
        }
        submitted = draft
        busy = true
        status = ""
        write(record)
    }

    func abort() { if ready && busy { write(["type": "abort", "id": "abort"]) } }

    private func receive(_ data: Data, token: UUID) {
        guard token == attempt, !closed,
              let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        switch record["type"] as? String {
        case "response":
            let payload = record["data"] as? [String: Any]
            guard record["success"] as? Bool == true else {
                status = record["error"] as? String ?? "Agent rejected the request."
                if record["id"] as? String == "send" { busy = false; submitted = nil }
                return
            }
            switch record["id"] as? String {
            case "history":
                historyReload &+= 1
                history = (payload?["messages"] as? [[String: Any]] ?? []).reduce(into: []) { Turn.append($1, to: &$0) }
            case "state":
                ready = true
                busy = payload?["isStreaming"] as? Bool ?? false
                status = ""
            case "send":
                if draft == submitted { draft = "" }
                submitted = nil
                if payload?["disposition"] as? String == "handled" { busy = false }
            default: break
            }
        case "agent_start": busy = true
        case "message_update":
            if let event = record["assistantMessageEvent"] as? [String: Any], event["type"] as? String == "text_delta" {
                partial += event["delta"] as? String ?? ""
            }
        case "message_end":
            if let message = record["message"] as? [String: Any] {
                Turn.append(message, to: &history)
                if message["role"] as? String == "assistant" {
                    partial = ""
                    if let error = message["errorMessage"] as? String { status = error }
                }
            }
        case "agent_settled":
            busy = false
            write(["type": "get_messages", "id": "history"])
        case "relay_error":
            if submitted != nil { submitted = nil; busy = false }
            status = record["message"] as? String ?? "Relay unavailable."
        default: break
        }
    }

    private func disconnected(_ token: UUID) {
        guard token == attempt, !closed else { return }
        attempt = UUID()
        releaseConnection()
        ready = false
        busy = false
        partial = ""
        if submitted != nil { status = "Disconnected. Check history before resending."; submitted = nil }
        else if status.isEmpty || status == "Connecting…" { status = "Waiting for the chat relay…" }
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { self?.connect() }
        }
    }

    private func releaseConnection() {
        if let child = process, child.isRunning { child.terminate() }
        process = nil
        if let input { writes.async { try? input.close() } }
        input = nil
    }

    func showMarketOutput(_ output: [Turn], inProgress: Bool = false) {
        busy = inProgress
        historyReload &+= 1
        history = output
    }

    func stopObserving() {
        guard observedThread != nil else { return }
        attempt = UUID()
        ready = false
        busy = false
        partial = ""
        retry?.cancel()
        releaseConnection()
    }

    func close() { closed = true; retry?.cancel(); releaseConnection() }
    func focus() { focusRequest += 1 }
    func unfocus() {}
    func triggerFlash() {
        guard NotificationAreaFlashSettings.isEnabled() else { return }
        focusFlashToken += 1
    }
}

struct GizmoChatView: View {
    @ObservedObject var panel: GizmoChatPanel
    var participant: String? = nil
    let focused: Bool
    let actionBorderColor: Color
    let requestFocus: () -> Void
    @FocusState private var composing: Bool

    private var chatFont: Font { .c12(size: 13.5) }

    var body: some View {
        VStack(spacing: 0) {
            GizmoTranscript(panel: panel, participant: participant, source: "You")
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if !panel.status.isEmpty { Text(panel.status).foregroundStyle(.secondary) }
                HStack(alignment: .bottom) {
                    TextField("Message \(participant ?? "Gizmo")", text: $panel.draft, axis: .vertical)
                        .lineLimit(1...8).textFieldStyle(.plain).focused($composing)
                        .onSubmit { panel.send() }
                        .accessibilityIdentifier("gizmo.message")
                    Group {
                        if panel.busy { Button("Stop") { panel.abort() } }
                        if !panel.busy || participant != nil {
                            Button(panel.busy ? "Queue" : "Send") { panel.send() }
                                .disabled(!panel.ready || panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .buttonStyle(GizmoActionButtonStyle(font: chatFont, borderColor: actionBorderColor))
                }
            }.padding()
        }
        .font(chatFont)
        .onAppear { panel.connect(); if focused { composing = true } }
        .onChange(of: panel.focusRequest) { composing = true }
        .onChange(of: focused) { composing = focused }
        .onChange(of: composing) { if composing && !focused { requestFocus() } }
    }

}

private struct GizmoActionButtonStyle: ButtonStyle {
    let font: Font
    let borderColor: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .foregroundStyle(isEnabled ? Color.primary : .secondary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .contentShape(Rectangle())
            .overlay {
                WorkspaceGroupOutline(color: configuration.isPressed ? .primary : borderColor,
                                      active: configuration.isPressed)
            }
    }
}

/// One document owns the transcript scroll position and text selection across RPC updates.
private struct GizmoTranscript: NSViewRepresentable {
    @ObservedObject var panel: GizmoChatPanel
    var participant: String? = nil
    var source = "Market"

    func makeCoordinator() -> Coordinator { Coordinator() }

    // WebKit can't see the fonts the app registers. Give this local document
    // the same face the native composer uses.
    private static let fontScript: WKUserScript? = {
        guard !C12Typeface.webFonts.isEmpty else { return nil }
        let faces = C12Typeface.webFonts.map {
            "new FontFace('Ioskeley Mono', 'url(data:font/woff2;base64,\($0.base64))', { weight: '\($0.weight)' })"
        }.joined(separator: ",\n")
        let source = """
        window.gizmoFontReady = Promise.all([\(faces)]
            .map(face => face.load().then(font => document.fonts.add(font)))).catch(() => {});
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }()

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        if let script = Self.fontScript { configuration.userContentController.addUserScript(script) }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        if let page = Bundle.main.url(forResource: "gizmo", withExtension: "html", subdirectory: "markdown-viewer") {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.source = source
        context.coordinator.participant = participant
        context.coordinator.panel = panel
        context.coordinator.update(view)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var source = "Market"
        var participant: String?
        weak var panel: GizmoChatPanel?
        private var loaded = false
        private var sending = false
        private var revision = -1
        private var reload = -1
        private var count = 0
        private var busy = false
        private var partial = ""

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            reload = -1
            update(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            loaded = false
            webView.reload()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated {
                if let url = action.request.url, ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            } else {
                decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
            }
        }

        func update(_ view: WKWebView) {
            guard loaded, !sending, let panel,
                  reload != panel.historyReload || revision != panel.historyRevision ||
                  partial != panel.partial || busy != panel.busy else { return }
            let turns = panel.history
            // RPC deltas affect the current turn. Appending a turn can also settle its predecessor.
            let start = reload == panel.historyReload ? max(0, min(count, turns.count) - 1) : 0
            let changedMessages = revision != panel.historyRevision || reload != panel.historyReload
            let rows: [[String: Any]] = turns.indices.dropFirst(start).map { index in
                let turn = turns[index]
                let latest = index == turns.count - 1
                var row: [String: Any] = [
                    "label": latest && panel.busy && turn.reply == nil ? "Working..." :
                        turn.elapsed.map { "Worked for " + $0 } ?? "Activity",
                    "partial": latest ? panel.partial : ""
                ]
                if let participant {
                    row["speaker"] = participant
                    row["source"] = turn.userLabel ?? source
                    if turn.activity.isEmpty && !panel.busy { row["label"] = "" }
                }
                if changedMessages {
                    row["user"] = turn.user.map { $0 as Any } ?? NSNull()
                    row["reply"] = turn.reply.map { $0 as Any } ?? NSNull()
                    row["steps"] = turn.activity.map {
                        ["author": $0.author == "Gizmo" ? participant ?? "Gizmo" : $0.author,
                         "text": $0.text, "literal": $0.literal] as [String: Any]
                    }
                }
                return row
            }
            revision = panel.historyRevision
            reload = panel.historyReload
            count = turns.count
            partial = panel.partial
            busy = panel.busy
            sending = true
            view.callAsyncJavaScript("await window.gizmoFontReady; updateTranscript(start, rows)", arguments: ["start": start, "rows": rows],
                                     in: nil, in: .page) { [weak self, weak view] _ in
                guard let self, let view else { return }
                self.sending = false
                self.update(view)
            }
        }
    }
}

extension Panel {
    var agoraPanelObserver: AgoraObserverDescriptor? {
        if let chat = self as? GizmoChatPanel {
            return .init(root: chat.root.path, market: "gizmo", participant: "pi", stream: .agent, thread: true)
        }
        return (self as? TerminalPanel)?.agoraObserver
    }
}

/// Keep the existing observer binding so restored tabs and graph selection target the same participant.
struct GremlinPaneHost<Content: View>: View {
    @ObservedObject var panel: TerminalPanel
    let visible: Bool
    let focused: Bool
    let actionBorderColor: Color
    let requestFocus: () -> Void
    @ViewBuilder var content: (_ terminalVisible: Bool) -> Content
    @State private var console = false

    var body: some View {
        if let observer = panel.gremlinTranscriptObserver, let market = observer.market,
           let name = observer.participant, AgoraObserverDescriptor.validID(name),
           AgoraObserverDescriptor.validID(market) {
            VStack(spacing: 0) {
                ZStack {
                    // Ghostty lives in a window portal. Keep its anchor mounted so
                    // the portal receives the visibility change in both directions.
                    content(visible && console)
                        .opacity(console ? 1 : 0)
                        .allowsHitTesting(console)
                        .accessibilityHidden(!console)
                    if !console {
                        GremlinMarketTranscript(root: URL(fileURLWithPath: observer.root), market: market,
                                                name: name, visible: visible, thread: observer.thread == true, focused: focused, actionBorderColor: actionBorderColor, requestFocus: requestFocus)
                            .id(observer)
                            .simultaneousGesture(TapGesture().onEnded { requestFocus() })
                    }
                }
                Divider()
                HStack {
                    Spacer()
                    Button(console ? "Transcript" : "Console") { console.toggle() }
                        .font(.c12(size: 12))
                        .buttonStyle(.plain)
                }.padding(.horizontal, 12).padding(.vertical, 6)
            }
        } else {
            content(visible)
        }
    }
}

private struct GremlinMarketTranscript: View {
    let root: URL
    let market: String
    let name: String
    let visible: Bool
    let focused: Bool
    let actionBorderColor: Color
    let thread: Bool
    let requestFocus: () -> Void
    @State private var marketDraft = ""
    @State private var marketError = ""
    @State private var marketOnline = false
    @StateObject private var panel: GizmoChatPanel
    @State private var status = "Waiting for agent output…"
    @State private var followsRPC = false

    init(root: URL, market: String, name: String, visible: Bool, thread: Bool, focused: Bool, actionBorderColor: Color, requestFocus: @escaping () -> Void) {
        self.focused = focused
        self.actionBorderColor = actionBorderColor
        self.requestFocus = requestFocus
        self.thread = thread
        self.root = root
        self.market = market
        self.name = name
        self.visible = visible
        _panel = StateObject(wrappedValue: GizmoChatPanel(root: root, observedThread: thread ? market : nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if followsRPC {
                GizmoChatView(panel: panel, participant: name, focused: focused,
                              actionBorderColor: actionBorderColor, requestFocus: requestFocus)
            } else {
                GizmoTranscript(panel: panel, participant: name, source: thread ? "Assignment" : "Market")
                Divider()
                Text(marketError.isEmpty ? status : marketError)
                    .font(.c12(size: 13.5)).foregroundStyle(.secondary).padding(12)
                if !thread && marketOnline {
                    HStack {
                        TextField("Message \(name)", text: $marketDraft, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1...8).onSubmit { sendMarketMessage() }
                        Button("Send") { sendMarketMessage() }
                            .disabled(marketDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .buttonStyle(GizmoActionButtonStyle(font: .c12(size: 13.5), borderColor: actionBorderColor))
                    }.font(.c12(size: 13.5)).padding()
                }
            }
        }
        .task(id: visible) {
            guard visible else { panel.stopObserving(); return }
            let reader = MarketOutputReader(directory: root.appendingPathComponent("runtime/\(market)"), name: name)
            while !Task.isCancelled {
                let rpc = thread && GizmoChatPanel.isGremlinRPC(root: root, thread: market)
                if rpc {
                    followsRPC = true
                    if !panel.ready { panel.connect() }
                    status = "Following conversation"
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                if followsRPC {
                    panel.stopObserving()
                    followsRPC = false
                }
                let update = thread ? await reader.pollThread() : await reader.poll()
                if Task.isCancelled { return }
                if thread, update.rows != nil, let saved = await reader.savedChat() {
                    var turns = saved.reduce(into: [GizmoChatPanel.Turn]()) { turns, data in
                        if let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                            GizmoChatPanel.Turn.append(message, to: &turns)
                        }
                    }
                    if let last = turns.indices.last, turns[last].reply == nil,
                       let summary = await reader.finishedSummary() {
                        turns[last].reply = summary
                    }
                    panel.showMarketOutput(turns)
                } else if let rows = update.rows {
                    panel.showMarketOutput(rows.map { row in
                        GizmoChatPanel.Turn(user: row.source, userLabel: row.userLabel, activity: row.steps.map {
                            GizmoChatPanel.Activity(author: $0.author, text: $0.text, literal: true)
                        }, reply: row.reply, started: row.started, ended: row.ended)
                    }, inProgress: rows.last?.active == true)
                }
                marketOnline = !thread && update.status != "Offline" && update.status != "Market finished"
                status = update.status
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        .onDisappear { panel.stopObserving() }
    }

    private func sendMarketMessage() {
        let text = marketDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            try MarketOutputReader.enqueue(text, directory: root.appendingPathComponent("runtime/\(market)"), name: name)
            marketDraft = ""
            marketError = ""
        } catch {
            marketError = error.localizedDescription
        }
    }

}

/// Tail the participant's local ledger replica. Empty consensus blocks never become transcript rows.
private actor MarketOutputReader {
    struct Step: Sendable {
        let author: String
        let text: String
    }
    struct Row: Sendable {
        var source: String?
        var userLabel: String?
        var reply: String?
        var steps: [Step] = []
        var started: Double?
        var ended: Double?
        var active = false
    }
    let directory: URL
    let name: String
    private var file: FileHandle?
    private var inode: UInt64?
    private var offset: UInt64 = 0
    private var pending = Data()
    private var history: [Row] = []
    private var first = true
    private var finished = false

    init(directory: URL, name: String) {
        self.directory = directory
        self.name = name
    }

    private func row(_ fields: [String], author: String) -> Row? {
        guard let kind = fields.first else { return nil }
        if kind == "post", fields.count >= 3 {
            return author == name ? Row(source: nil, reply: fields[2]) : Row(source: fields[2], reply: nil)
        }
        guard author == name else { return nil }
        let text: String
        switch kind {
        case "tbid" where fields.count >= 5: text = fields[3] + "\n\n" + fields[4]
        case "bid" where fields.count >= 4: text = fields[3]
        case "reject" where fields.count >= 3: text = "Rejected bid " + fields[1] + "\n\n" + fields[2]
        case "attest" where fields.count >= 3:
            let reason = fields.dropFirst(fields[2] == "yes" ? 4 : 3).first
            text = "Bid " + fields[1] + " · " + fields[2] + (reason.map { "\n\n" + $0 } ?? "")
        case "merge" where fields.count >= 2: text = "Proposed merging bid " + fields[1]
        case "close" where fields.count >= 2: text = "Closed task " + fields[1]
        default: return nil
        }
        return Row(source: nil, reply: text)
    }

    private struct ThreadOutput: Decodable {
        struct Landing: Decodable {
            var title: String?
            var note: String?
        }
        let state: String
        var summary: String?
        var landings: [Landing]?
    }

    func savedChat() -> [Data]? {
        let file = directory.appendingPathComponent(".gremlin-sessions/chat.sqlite")
        var database: OpaquePointer?
        guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            return nil
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let sql = "SELECT body FROM (SELECT rowid,body FROM messages ORDER BY rowid DESC LIMIT 1000) ORDER BY rowid"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var rows = [Data]()
        while sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) {
            rows.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
        }
        return rows
    }

    func finishedSummary() -> String? {
        guard let lastThreadState, let state = try? JSONDecoder().decode(ThreadOutput.self, from: lastThreadState),
              state.state == "finished" else { return nil }
        return state.summary
    }

    private var lastThreadState: Data?
    func pollThread() -> (rows: [Row]?, status: String) {
        guard let bytes = try? Data(contentsOf: directory.appendingPathComponent("thread.json")),
              let state = try? JSONDecoder().decode(ThreadOutput.self, from: bytes)
        else { return (nil, "Offline") }
        guard bytes != lastThreadState else { return (nil, state.state.capitalized) }
        lastThreadState = bytes
        var rows = [Row]()
        if let goal = try? String(contentsOf: directory.appendingPathComponent("GOAL.md"), encoding: .utf8) {
            rows.append(Row(source: goal, reply: nil))
        }
        for landing in (state.landings ?? []).suffix(200) {
            let text = [landing.title, landing.note].compactMap { $0 }.filter { !$0.isEmpty }
            if !text.isEmpty { rows.append(Row(source: nil, reply: text.joined(separator: "\n\n"))) }
        }
        if let summary = state.summary, !summary.isEmpty { rows.append(Row(source: nil, reply: summary)) }
        return (rows, state.state.capitalized)
    }

    private struct Event: Decodable {
        let kind: String
        let text: String
        let time: Double
    }

    private var journalSignature = [String]()
    private var agentRows = [Row]()
    private var workerOnline: Bool?

    private func refreshJournal() -> Bool {
        let participant = directory.appendingPathComponent("participants").appendingPathComponent(name)
        let files = ["transcript.previous", "transcript.jsonl"].map { participant.appendingPathComponent($0) }
        let signature = files.map { file -> String in
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) else { return "" }
            return "\(attrs[.systemFileNumber] ?? "")/\(attrs[.size] ?? "")/\(attrs[.modificationDate] ?? "")"
        }
        guard signature != journalSignature else { return false }
        journalSignature = signature
        var rows = [Row]()
        let decoder = JSONDecoder()
        for file in files {
            guard let bytes = try? Data(contentsOf: file) else { continue }
            for line in bytes.split(separator: 10) {
                guard let event = try? decoder.decode(Event.self, from: Data(line)) else { continue }
                if event.kind == "thinking" || event.kind == "compacting" || rows.last?.active != true {
                    if let last = rows.indices.last, rows[last].active {
                        rows[last].active = false
                        rows[last].ended = event.time
                    }
                    rows.append(Row(started: event.time, active: true))
                }
                let i = rows.count - 1
                switch event.kind {
                case "thinking": continue
                case "compacting": rows[i].steps.append(Step(author: name, text: "Summarizing earlier turns"))
                case "command": rows[i].steps.append(Step(author: "run_bash(...)", text: event.text))
                case "result", "error", "rejected", "compacted", "submit", "activity":
                    let label: String
                    switch event.kind {
                    case "result": label = "Shell result"
                    case "error": label = "Model error"
                    case "rejected": label = "Reply rejected by the action parser"
                    case "submit": label = "Completion requested"
                    case "compacted": label = "Context summary finished"
                    default: label = "Recorded activity"
                    }
                    if !event.text.isEmpty && event.kind != "activity" {
                        rows[i].steps.append(Step(author: label, text: event.text))
                    }
                    rows[i].active = false
                    rows[i].ended = event.time
                    if event.kind == "result" {
                        let command = rows[i].steps.first(where: { $0.author == "run_bash(...)" })?.text
                        let program = command?.split(whereSeparator: { $0.isWhitespace }).first
                        let status = event.text.components(separatedBy: .newlines).first ?? label
                        rows[i].reply = program.map { "\($0.prefix(60)) · \(status)" } ?? status
                    } else {
                        rows[i].reply = event.kind == "activity" ? event.text : label
                    }
                default: continue
                }
            }
        }
        agentRows = Array(rows.suffix(200))
        return true
    }

    // Publish through the same participant-scoped answer inbox that the
    // resident worker already claims. The rename makes partial requests invisible.
    static func enqueue(_ text: String, directory: URL, name: String) throws {
        guard text.utf8.count <= 256 * 1024 else {
            throw NSError(domain: "Agora", code: 1, userInfo: [NSLocalizedDescriptionKey: "Message exceeds 256 KiB."])
        }
        let inbox = directory.appendingPathComponent("net/.standalone/\(name)/inbox")
        let fm = FileManager.default
        let timestamp = Int(Date().timeIntervalSince1970)
        let nonce = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let id = "\(timestamp)-\(nonce)"
        let staging = inbox.appendingPathComponent(".chat-\(nonce)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let prompt = "Operator message to \(name). Reply with a JSON object containing a string field named answer using market-inbox reply \(id). Then continue your market assignment.\n\n" + text
        for (file, value) in [("operator-message", text), ("kind", "answer"), ("deadline", String(timestamp + 1800)), ("prompt.txt", prompt)] {
            try Data(value.utf8).write(to: staging.appendingPathComponent(file))
        }
        try fm.moveItem(at: staging, to: inbox.appendingPathComponent(id))
    }

    private var previousMessages = [String]()
    private func operatorRows(in inbox: URL) -> ([Row], Bool) {
        let requests = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        var rows = [Row]()
        var signature = [String]()
        for request in requests.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !request.lastPathComponent.hasPrefix(".") {
            guard let prompt = try? String(contentsOf: request.appendingPathComponent("operator-message"), encoding: .utf8) else { continue }
            let raw = try? Data(contentsOf: request.appendingPathComponent("reply.txt"))
            let reply = raw.flatMap { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["answer"] as? String ?? String(data: $0, encoding: .utf8) }
            let deadline = (try? String(contentsOf: request.appendingPathComponent("deadline"), encoding: .utf8)).flatMap(Double.init) ?? 0
            let answer = reply ?? (Date().timeIntervalSince1970 >= deadline ? "Delivery expired" : "Queued for " + name)
            rows.append(Row(source: prompt, userLabel: "You", reply: answer))
            signature.append(request.lastPathComponent + answer)
        }
        let changed = signature != previousMessages
        previousMessages = signature
        return (rows, changed)
    }

    func poll() -> (rows: [Row]?, status: String) {
        let node = directory.appendingPathComponent("net/\(name)")
        let url = node.appendingPathComponent("blocks.log")
        var changed = first
        first = false
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let number = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value {
            if inode != number || (attrs[.size] as? NSNumber)?.uint64Value ?? 0 < offset {
                file = try? FileHandle(forReadingFrom: url)
                inode = file == nil ? nil : number
                offset = 0
                pending.removeAll()
                history.removeAll()
                changed = true
            }
            if let data = try? file?.read(upToCount: 1 << 20), !data.isEmpty {
                offset += UInt64(data.count)
                pending.append(data)
                while let end = pending.firstIndex(of: 10) {
                    let bytes = pending[..<end]
                    if let block = try? JSONDecoder().decode(Block.self, from: bytes) {
                        for tx in block.txs {
                            if let record = try? JSONDecoder().decode(Transaction.self, from: Data(tx.utf8)),
                               let entry = row(record.fields, author: record.agent) {
                                history.append(entry)
                                changed = true
                            }
                        }
                    }
                    pending.removeSubrange(...end)
                }
                if history.count > 200 { history.removeFirst(history.count - 200) }
            }
        }
        struct NodeState: Decodable { let finished: Bool }
        if let data = try? Data(contentsOf: node.appendingPathComponent("status.json")),
           let state = try? JSONDecoder().decode(NodeState.self, from: data) { finished = state.finished }
        let worker = directory.appendingPathComponent("processes/worker-\(name).json")
        let online = FileManager.default.fileExists(atPath: worker.path)
        let journalChanged = refreshJournal()
        changed = changed || journalChanged || online != workerOnline
        workerOnline = online
        var transcript = history + agentRows
        if (!online || finished), let i = transcript.indices.last { transcript[i].active = false }
        let status = finished ? "Market finished" : !online ? "Offline" :
            history.isEmpty ? "Waiting for agent output…" : "Following market output"
        let inbox = directory.appendingPathComponent("net/.standalone/\(name)/inbox")
        let (messages, messagesChanged) = operatorRows(in: inbox)
        transcript += messages
        changed = changed || messagesChanged
        if online, !finished, let requests = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) {
            for request in requests where FileManager.default.fileExists(atPath: request.appendingPathComponent("claimed").path) {
                let kind = try? String(contentsOf: request.appendingPathComponent("kind"), encoding: .utf8)
                if kind?.trimmingCharacters(in: .whitespacesAndNewlines) == "patch" {
                    return (changed ? transcript : nil, "Working on a bid")
                }
            }
        }
        return (changed ? transcript : nil, status)
    }

    private struct Block: Decodable { let txs: [String] }
    private struct Transaction: Decodable { let agent: String; let fields: [String] }
}
