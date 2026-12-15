import AppKit
import CryptoKit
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
                    turns[i].activity.append(Activity(author: message["toolName"] as? String ?? "Tool", text: text, literal: true))
                }
                return
            }
            let toolStep = message["stopReason"] as? String == "toolUse" || blocks.contains { $0["type"] as? String == "toolCall" }
            var answer: [String] = []
            for block in blocks {
                switch block["type"] as? String {
                case "toolCall":
                    turns[i].activity.append(Activity(author: "Tool", text: block["name"] as? String ?? "Tool call", literal: true))
                case "text":
                    guard let part = block["text"] as? String, !part.isEmpty else { continue }
                    var commentary = false
                    if let signature = block["textSignature"] as? String,
                       let fields = (try? JSONSerialization.jsonObject(with: Data(signature.utf8))) as? [String: Any] {
                        commentary = fields["phase"] as? String == "commentary"
                    }
                    if toolStep || commentary { turns[i].activity.append(Activity(author: "Gizmo", text: part)) }
                    else { answer.append(part) }
                default: break
                }
            }
            if blocks.isEmpty && !text.isEmpty { answer.append(text) }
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

    private var process: Process?
    private var input: FileHandle?
    private var attempt = UUID()
    private var retry: Task<Void, Never>?
    private var closed = false
    private var submitted: String?
    private let writes = DispatchQueue(label: "c12.gizmo.write")

    init(root: URL, id: UUID = UUID(), createdAt: Date? = Date()) {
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
        guard !closed, process == nil, Self.isRPC(in: root) else { return }
        let token = UUID()
        attempt = token
        let child = Process(), outgoing = Pipe(), incoming = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        // A short relative socket path also works under long registry paths.
        child.currentDirectoryURL = root.appendingPathComponent("runtime/gizmo")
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
        guard ready, !busy, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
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
        else if status.isEmpty || status == "Connecting…" { status = "Waiting for the Gizmo relay…" }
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
    let focused: Bool
    let actionBorderColor: Color
    let requestFocus: () -> Void
    @FocusState private var composing: Bool

    private var chatFont: Font {
        NSFont(name: "DepartureMono-Regular", size: 13.5).map { Font($0) } ?? .system(.body, design: .monospaced)
    }

    var body: some View {
        VStack(spacing: 0) {
            GizmoTranscript(panel: panel)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if !panel.status.isEmpty { Text(panel.status).foregroundStyle(.secondary) }
                HStack(alignment: .bottom) {
                    TextField("Message Gizmo", text: $panel.draft, axis: .vertical)
                        .lineLimit(1...8).textFieldStyle(.plain).focused($composing)
                        .onSubmit { panel.send() }
                        .accessibilityIdentifier("gizmo.message")
                    Group {
                        if panel.busy { Button("Stop") { panel.abort() } }
                        else { Button("Send") { panel.send() }.disabled(!panel.ready || panel.draft.isEmpty) }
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

    func makeCoordinator() -> Coordinator { Coordinator() }

    // WebKit can hide user-installed fonts from CSS font matching. Give only this
    // local document the same installed face that the native composer resolved.
    private static let fontScript: WKUserScript? = {
        guard let font = NSFont(name: "DepartureMono-Regular", size: 13.5),
              let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL,
              let bytes = try? Data(contentsOf: url) else { return nil }
        let source = """
        const face = new FontFace("Gizmo Departure Mono", "url(data:font/otf;base64,\(bytes.base64EncodedString()))");
        window.gizmoFontReady = face.load().then(font => document.fonts.add(font)).catch(() => {});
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
        context.coordinator.panel = panel
        context.coordinator.update(view)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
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
                    "label": latest && panel.busy && turn.reply == nil ? "Thinking..." :
                        turn.elapsed.map { "Thought for " + $0 } ?? "Activity",
                    "partial": latest ? panel.partial : ""
                ]
                if changedMessages {
                    row["user"] = turn.user.map { $0 as Any } ?? NSNull()
                    row["reply"] = turn.reply.map { $0 as Any } ?? NSNull()
                    row["steps"] = turn.activity.map { ["author": $0.author, "text": $0.text, "literal": $0.literal] as [String: Any] }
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
