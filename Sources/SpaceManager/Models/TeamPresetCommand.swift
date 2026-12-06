import Foundation

struct TeamPresetCommand: Sendable {
    struct Destination: Sendable {
        let ws: String
        let tabID: String
        let workingDirectory: URL?
    }

    struct Outcome: Decodable, Sendable {
        struct Issue: Decodable, Sendable {
            let session: String?
            let error: String
        }
        let tab: String?
        let tabID: String?
        let errors: [Issue]
        let started: [String]?
        let attached: [String]?

        enum CodingKeys: String, CodingKey {
            case tab, errors, started, attached
            case tabID = "tab_id"
        }

        var didStartTeam: Bool { tab != nil || !(started ?? []).isEmpty || !(attached ?? []).isEmpty }
        var detachedSessions: [String] {
            let placed = Set(attached ?? [])
            return (started ?? []).filter { !placed.contains($0) }
        }

        func confirmsFill(of target: String, memberCount: Int) -> Bool {
            guard errors.isEmpty, tab == target, tabID == target, let started, let attached else { return false }
            return started.count == memberCount && Set(started).count == memberCount && started == attached
        }
    }

    private let executable: URL?
    private let environment: [String: String]?

    init(executable: URL? = nil, environment: [String: String]? = nil) {
        self.executable = executable
        self.environment = environment
    }

    func catalog() async throws -> [TeamPreset] {
        try await Task.detached(priority: .userInitiated) {
            let data = try self.run(["team", "kinds"], cwd: nil, custom: nil, timeout: 15)
            return try TeamPreset.catalog(from: data)
        }.value
    }

    func launch(name: String, destination: Destination, draft: TeamPreset, original: TeamPreset?) async throws -> Outcome {
        try await Task.detached(priority: .userInitiated) {
            guard !destination.ws.isEmpty, !destination.tabID.isEmpty, !name.isEmpty,
                  !name.hasPrefix("-"), draft.isComplete else {
                throw TeamPresetError("팀 이름, 대상 탭, 하니스, 모델, effort를 확인하세요.")
            }
            let key: String
            let custom: TeamKind?
            if case .catalog(let catalogKey) = draft.id, let original, original.id == draft.id,
               original.lead == draft.lead, original.workers == draft.workers {
                key = catalogKey
                custom = nil
            } else {
                key = "sm-custom"
                custom = draft.customKind
            }
            let data = try self.run(["team", "new", name, "--ws", destination.ws, "--tab", destination.tabID,
                                     "--kind", key, "--layout", draft.layout.rawValue],
                                    cwd: destination.workingDirectory,
                                    custom: custom.map { [key: $0] }, timeout: 300)
            do {
                return try JSONDecoder().decode(Outcome.self, from: data)
            } catch {
                throw TeamPresetError("orch 응답을 확인할 수 없습니다. 다시 열기 전에 탭을 확인하세요. (\(error.localizedDescription))")
            }
        }.value
    }

    private func run(_ arguments: [String], cwd: URL?, custom: [String: TeamKind]?,
                     timeout: TimeInterval) throws -> Data {
        let files = FileManager.default
        var env = environment ?? ProcessInfo.processInfo.environment
        let path = environment == nil ? UserShellEnvironment.path : (env["PATH"] ?? "/usr/bin:/bin")
        env["PATH"] = path
        guard let executable = executable ?? path.split(separator: ":")
            .map({ URL(fileURLWithPath: String($0)).appendingPathComponent("orch") })
            .first(where: { files.isExecutableFile(atPath: $0.path) }) else {
            throw TeamPresetError("PATH에서 orch를 찾지 못했습니다.")
        }
        let folder = files.temporaryDirectory.appendingPathComponent("sm-orch-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }

        if let custom {
            let kindsFile = folder.appendingPathComponent("kinds.json")
            try JSONEncoder().encode(custom).write(to: kindsFile)
            env["ORCH_KINDS"] = kindsFile.path
        }
        // Separate file handles keep JSON clean and avoid two pipes blocking each other.
        let stdout = folder.appendingPathComponent("stdout")
        let stderr = folder.appendingPathComponent("stderr")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let output = try FileHandle(forWritingTo: stdout)
        defer { try? output.close() }
        let logs = try FileHandle(forWritingTo: stderr)
        defer { try? logs.close() }
        let process = Process()
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        process.executableURL = executable
        process.arguments = arguments
        process.environment = env
        process.currentDirectoryURL = cwd ?? files.homeDirectoryForCurrentUser
        process.standardOutput = output
        process.standardError = logs
        process.standardInput = FileHandle.nullDevice
        try process.run()
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            throw TeamPresetError("orch 응답 시간이 초과되었습니다. 다시 열기 전에 탭을 확인하세요.")
        }
        let data = try Data(contentsOf: stdout)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let details = String(decoding: (try? Data(contentsOf: stderr)) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let message = details.isEmpty ? fallback : details
            throw TeamPresetError(message.isEmpty ? "orch 종료 코드: \(process.terminationStatus)" : String(message.suffix(1600)))
        }
        return data
    }
}
