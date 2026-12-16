import Foundation
import CryptoKit
import Darwin

/// Commands, observers and saved bindings share the canonical registry root.
struct AgoraServiceConfiguration: Equatable, Sendable {
    let executable: URL
    let stateDirectory: URL
    var displayName: String = "Agora"

    static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                        bundleID: String? = Bundle.main.bundleIdentifier,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self? {
        if environment["C12_AGORA_ENABLED"] == "0" { return nil }
        guard environment["C12_AGORA_ENABLED"] == "1" || bundleID == "com.stage11.c11.c12" else { return nil }
        let installed = home.appendingPathComponent(".local/bin/agora")
        let fallback = FileManager.default.isExecutableFile(atPath: installed.path)
            ? installed : home.appendingPathComponent("rococompute/agora/agora")
        let executable = URL(fileURLWithPath: environment["C12_AGORA_EXECUTABLE"] ?? fallback.path)
            .standardizedFileURL.resolvingSymlinksInPath()
        let project = environment["AGORA_PROJECT"].map { URL(fileURLWithPath: $0) } ?? home
        let state = URL(fileURLWithPath: environment["AGORA_HOME"] ?? project.appendingPathComponent(".agora").path)
            .standardizedFileURL.resolvingSymlinksInPath()
        return Self(executable: executable, stateDirectory: state)
    }

    private struct Record: Decodable {
        let version: Int
        let id, name, root, executable: String
    }

    private static var recordDirectory: URL {
        if let path = ProcessInfo.processInfo.environment["AGORA_DISCOVERY_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/agora/registries")
    }

    private static func identity(_ root: String) -> String {
        SHA256.hash(data: Data(root.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func trusted(_ url: URL, kind: mode_t) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_uid == getuid() &&
            (st.st_mode & S_IFMT) == kind && st.st_mode & 0o022 == 0
    }

    private static func readRecord(_ file: URL) -> Self? {
        guard trusted(file, kind: S_IFREG),
              let bytes = try? Data(contentsOf: file), bytes.count <= 65536,
              let r = try? JSONDecoder().decode(Record.self, from: bytes), r.version == 1,
              r.root.hasPrefix("/"), r.executable.hasPrefix("/"), !r.name.isEmpty,
              file.lastPathComponent == r.id + ".json", r.id == identity(r.root) else { return nil }
        let root = URL(fileURLWithPath: r.root).standardizedFileURL.resolvingSymlinksInPath()
        guard root.path == r.root else { return nil }
        return Self(executable: URL(fileURLWithPath: r.executable), stateDirectory: root, displayName: r.name)
    }

    static func discovered() -> [Self] {
        let directory = recordDirectory
        guard trusted(directory, kind: S_IFDIR),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }.compactMap(readRecord)
    }

    static func forObserver(root: String) -> Self? {
        guard let primary = resolve() else { return nil }
        if primary.stateDirectory.path == root { return primary }
        let directory = recordDirectory
        guard trusted(directory, kind: S_IFDIR) else { return nil }
        return readRecord(directory.appendingPathComponent(identity(root) + ".json"))
    }

    var bindingKey: String {
        "c12.agora.bindings." + Self.identity(stateDirectory.path)
    }
    func environment(_ inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var result = inherited
        result["AGORA_HOME"] = stateDirectory.path
        let path = inherited["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let system = Set(["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin"])
        let finderPath = path.split(separator: ":").allSatisfy { system.contains(String($0)) }
        result["PATH"] = inherited["C12_AGORA_PATH"] ?? (finderPath ? "/opt/homebrew/bin:/usr/local/bin:" + path : path)
        return result
    }
    func command(_ arguments: [String]) -> String {
        (["/usr/bin/env", "AGORA_HOME=" + stateDirectory.path, "PATH=" + environment()["PATH"]!, executable.path] + arguments)
            .map(Self.quote).joined(separator: " ")
    }
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// Restore only Agora-owned views and terminals. The descriptor carries no shell command.
struct AgoraObserverDescriptor: Codable, Hashable, Sendable {
    let root: String
    let market: String?
    let participant: String?
    enum Stream: String, Codable, Sendable { case agent, node, browser, builds }
    var stream: Stream? = nil

    var browserID: String? = nil
    var thread: Bool? = nil

    static func validBrowserID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard let first = bytes.first, (97...122).contains(first), bytes.count <= 40 else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
    var key: String {
        guard let market else { return "overview" }
        let base = participant.map { "market/\(market)/participant/\($0)" } ?? "market/\(market)"
        return (stream.map { base + "/" + $0.rawValue } ?? base) + (browserID.map { "/" + $0 } ?? "")
    }
    static func browserViewer(at url: URL?, configuration: AgoraServiceConfiguration?) -> Self? {
        guard let url, url.isFileURL, let configuration else { return nil }
        let prefix = configuration.stateDirectory.appendingPathComponent("runtime").pathComponents
        let path = url.standardizedFileURL.pathComponents
        guard path.starts(with: prefix) else { return nil }
        let parts = Array(path.dropFirst(prefix.count))
        guard parts.count == 5, validID(parts[0]), parts[1] == "participants",
              validID(parts[2]), parts[3] == "browsers", parts[4].hasSuffix(".html") else { return nil }
        let id = String(parts[4].dropLast(5))
        guard validBrowserID(id) else { return nil }
        return Self(root: configuration.stateDirectory.path, market: parts[0], participant: parts[2],
                    stream: .browser, browserID: id)
    }

    func browserViewerURL(configuration: AgoraServiceConfiguration) -> URL? {
        guard stream == .browser, root == configuration.stateDirectory.path,
              let market, Self.validID(market), let participant, Self.validID(participant),
              let browserID, Self.validBrowserID(browserID) else { return nil }
        let url = configuration.stateDirectory.appendingPathComponent(
            "runtime/\(market)/participants/\(participant)/browsers/\(browserID).html")
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }
    func restoredCommand() -> String? {
        guard let config = AgoraServiceConfiguration.forObserver(root: root),
              let command = command(configuration: config) else { return nil }
        // A restored terminal may precede a registry mount or its executable.
        let executable = AgoraServiceConfiguration.quote(config.executable.path)
        let store = AgoraServiceConfiguration.quote(config.stateDirectory.appendingPathComponent("irmin").path)
        let script = "while [ ! -x " + executable + " ] || [ ! -d " + store +
            " ]; do /bin/sleep 2; done; exec " + command
        return "/bin/sh -c " + AgoraServiceConfiguration.quote(script)
    }

    func command(configuration: AgoraServiceConfiguration?) -> String? {
        guard let configuration, configuration.stateDirectory.path == root else { return nil }
        guard browserID == nil || stream == .browser else { return nil }
        if thread == true {
            guard let market, Self.validID(market), browserID == nil else { return nil }
            if participant == nil && stream == nil {
                return configuration.command(["thread", "panel", market])
            }
            guard let participant, Self.validID(participant), stream == .agent else { return nil }
            return configuration.command(["thread", "attach", market])
        }
        if let market {
            guard Self.validID(market) else { return nil }
            if stream == .builds {
                guard participant == nil else { return nil }
                return configuration.command(["market", "watch-builds", market])
            }
            if let participant {
                guard Self.validID(participant) else { return nil }
                if stream == .browser {
                    guard let browserID, Self.validBrowserID(browserID) else { return nil }
                    let path = URL(fileURLWithPath: root)
                        .appendingPathComponent("runtime/\(market)/participants/\(participant)/browsers/\(browserID).log")
                    return "/usr/bin/tail -n +1 -f " + AgoraServiceConfiguration.quote(path.path)
                }
                let args = ["participant", "watch", market, participant] + (stream.map { ["--" + $0.rawValue] } ?? [])
                return configuration.command(args)
            }
            guard stream == nil else { return nil }
            return configuration.command(["watch", market])
        }
        guard participant == nil, stream == nil else { return nil }
        return configuration.command(["service", "watch"])
    }
}

struct AgoraDatabase: Codable, Equatable, Sendable {
    let id: String
    let name: String
}

struct AgoraDatabaseNode: Encodable, Equatable {
    let database: AgoraDatabase
    var expanded = false
    var tables: [String] = []
    var error: String?
}

struct AgoraServiceSnapshot: Decodable, Sendable {
    struct Service: Decodable, Sendable { let running: Bool }
    struct Participant: Decodable, Sendable {
        let name: String
        let provider: String
        var browsers: [String]? = nil
        var stoppedBrowsers: [String]? = nil
        var remoteHost: String? = nil
    }
    struct Run: Decodable, Sendable {
        let id: String
        let state: [String]
        let participants: [Participant]
        var building: Bool? = nil
        var kind: String? = nil
        var orchestratorHost: String? = nil
        var placementHost: String? = nil
        var hasPendingLandings: Bool? = nil
        /// A thread's CI: "waiting" for a shared slot or "running".
        var ci: String? = nil

        var isThread: Bool { kind == "thread" }
        var showsThreadAgent: Bool { isThread && state.contains("running") }

        var workspaceTitle: String {
            if let reserved = orchestratorHost {
                let label = String(format: String(localized: "agora.orchestrator.reserved",
                                                  defaultValue: "%@ · orchestrator on %@"), id, reserved)
                guard showsThreadAgent, let placementHost else { return label }
                return String(format: String(localized: "agora.orchestrator.running",
                                             defaultValue: "%@ · running on %@"), label, placementHost)
            }
            if isThread { return id }
            let prefix = String(id.prefix { !$0.isNumber }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            return prefix.isEmpty ? id : prefix
        }
    }
    let version: Int
    let root: String
    let service: Service
    let runs: [Run]
    var databases: [AgoraDatabase]? = nil

    static func decode(_ data: Data, configuration: AgoraServiceConfiguration) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        let databases = value.databases ?? []
        guard Set(databases.map(\.id)).count == databases.count,
              databases.allSatisfy({ AgoraObserverDescriptor.validID($0.name) &&
                  $0.id == configuration.stateDirectory.appendingPathComponent("databases").appendingPathComponent($0.name).path }),
              value.version == 1, value.root == configuration.stateDirectory.path,
              Set(value.runs.map(\.id)).count == value.runs.count,
              value.runs.allSatisfy({ run in
                  AgoraObserverDescriptor.validID(run.id) &&
                  (!run.isThread || run.participants.count == 1) &&
                  Set(run.participants.map(\.name)).count == run.participants.count &&
                  run.participants.allSatisfy { AgoraObserverDescriptor.validID($0.name) }
              }) else { throw AgoraServiceError.invalidSnapshot }
        return value
    }
    struct View: Sendable {
        let title: String
        let observer: AgoraObserverDescriptor
    }
    var views: [View] {
        var result = [View(title: "Agora", observer: .init(root: root, market: nil, participant: nil))]
        for run in runs {
            result.append(View(title: run.workspaceTitle, observer: .init(root: root, market: run.id, participant: nil, thread: run.isThread ? true : nil)))
        }
        return result
    }

    func planURL(for run: Run) -> URL {
        URL(fileURLWithPath: root).appendingPathComponent("runtime", isDirectory: true)
            .appendingPathComponent(run.id, isDirectory: true).appendingPathComponent(run.isThread ? "PLAN.md" : "plan.md")
    }
}

enum AgoraServiceError: Error { case invalidSnapshot, timeout, failed(Int32), outputLimit }

enum AgoraServiceClient {
    /// Run only on the integration's background queue. A bounded subprocess
    /// cannot block AppKit or the terminal input/rendering paths.
    static func snapshot(configuration: AgoraServiceConfiguration) throws -> AgoraServiceSnapshot {
        guard FileManager.default.fileExists(atPath: configuration.stateDirectory.appendingPathComponent("irmin").path) else {
            throw AgoraServiceError.invalidSnapshot
        }
        let data = try execute(configuration: configuration, arguments: ["service", "snapshot", "--json"], timeout: 25)
        return try AgoraServiceSnapshot.decode(data, configuration: configuration)
    }

    static func tables(in database: AgoraDatabase, configuration: AgoraServiceConfiguration) throws -> [String] {
        struct Schema: Decodable { let id: String; let tables: [String] }
        let data = try execute(configuration: configuration,
                               arguments: ["service", "database-schema", database.name, "--json"],
                               timeout: 30, captureErrors: true)
        let schema = try JSONDecoder().decode(Schema.self, from: data)
        guard schema.id == database.id else { throw AgoraServiceError.invalidSnapshot }
        return schema.tables
    }

    static func teardown(run: AgoraServiceSnapshot.Run, configuration: AgoraServiceConfiguration) throws {
        _ = try execute(configuration: configuration, arguments: [run.isThread ? "thread" : "market", "teardown", run.id], timeout: 600, captureErrors: true)
    }

    private static func execute(configuration: AgoraServiceConfiguration, arguments: [String], timeout: TimeInterval, captureErrors: Bool = false) throws -> Data {
        let process = Process()
        process.executableURL = configuration.executable
        process.arguments = arguments
        process.currentDirectoryURL = configuration.executable.deletingLastPathComponent()
        process.environment = configuration.environment()
        let output = Pipe()
        process.standardOutput = output
        process.standardError = captureErrors ? output.fileHandleForWriting : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        // Drain concurrently; a large catalog must not block on a full pipe.
        let reader = DispatchGroup()
        let captured = AgoraCapturedOutput()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { reader.leave() }
            while let bytes = try? output.fileHandleForReading.read(upToCount: 65536), !bytes.isEmpty {
                if !captured.append(bytes) { process.terminate(); break }
            }
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            output.fileHandleForReading.closeFile()
            throw AgoraServiceError.timeout
        }
        guard reader.wait(timeout: .now() + 2) == .success else {
            output.fileHandleForReading.closeFile(); throw AgoraServiceError.timeout
        }
        let (data, overflow) = captured.value
        if overflow { throw AgoraServiceError.outputLimit }
        guard process.terminationStatus == 0 else {
            if captureErrors {
                let detail = String(decoding: data.suffix(2048), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !detail.isEmpty { throw NSError(domain: "Agora", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: detail]) }
            }
            throw AgoraServiceError.failed(process.terminationStatus)
        }
        return data
    }
}

private final class AgoraCapturedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var overflow = false
    func append(_ bytes: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard data.count + bytes.count <= 8 * 1024 * 1024 else { overflow = true; return false }
        data.append(bytes); return true
    }
    var value: (Data, Bool) {
        lock.lock(); defer { lock.unlock() }; return (data, overflow)
    }
}
