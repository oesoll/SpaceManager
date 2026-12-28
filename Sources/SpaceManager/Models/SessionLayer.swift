import Foundation

/// sm의 세션 층(`~/.smux/bin/sm-session`)을 부르는 곳. 세션을 띄우고 살려 두고 되살리는 일과
/// 배치(탭·패널)를 바꾸는 일은 모두 이 명령으로만 한다 — 앱도 에이전트도 같은 길을 쓴다(10/31 계약).
/// 앱은 화면 층이라 결과를 그릴 뿐이다.
enum SessionLayer {
    static var executable: String { NSHomeDirectory() + "/.smux/bin/sm-session" }

    struct Failure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    /// 명령 하나를 뒤에서 돌리고 표준 출력을 돌려준다. 실패하면 표준 오류의 마지막 줄을 담는다.
    static func run(_ arguments: [String], on queue: DispatchQueue = .global(qos: .userInitiated),
                    completion: @escaping (Result<Data, Failure>) -> Void) {
        queue.async {
            let result = runSync(arguments)
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func runSync(_ arguments: [String]) -> Result<Data, Failure> {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return .failure(Failure(message: "세션 층(~/.smux/bin/sm-session)이 이 기기에 없습니다"))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // Finder에서 뜬 앱의 PATH에는 ~/.smux/bin과 Homebrew가 없다. sm-session은 ssh·ccv·ccx를 이름으로 부른다.
        let extra = [NSHomeDirectory() + "/.smux/bin", NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return .failure(Failure(message: "sm-session 실행 실패: \(error.localizedDescription)"))
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let line = errorText.split(whereSeparator: \.isNewline).last.map(String.init) ?? "종료 코드 \(process.terminationStatus)"
            return .failure(Failure(message: line))
        }
        return .success(data)
    }

    /// 새 에이전트를 띄우는 인자. 모델·effort는 엔진의 래퍼(ccv·ccx)가 받는 모양으로 넘긴다.
    static func spawnArguments(_ spec: AgentLaunchSpec, pane: String?, workingDirectory: String,
                               host: String? = nil) -> [String] {
        var args = ["spawn", spec.name, "--kind", spec.engine.rawValue, "--cwd", workingDirectory]
        if let host { args += ["--host", host] }
        if let pane { args += ["--pane", pane] }
        args.append("--")
        switch spec.engine {
        case .claude:
            args += ["--model", spec.modelID, "--effort", spec.effort.rawValue]
        case .codex:
            args += ["-m", spec.modelID, "-c", "model_reasoning_effort=\(spec.effort.rawValue)"]
        case .agy:
            // agy names a model and its effort in one id (gemini-4-hydrogen-high); the catalog keeps the slot.
            args += ["--model", spec.modelID.replacingOccurrences(of: AgentModelCatalog.agyEffortSlot,
                                                                  with: spec.effort.rawValue)]
        }
        return args
    }

    static func layoutArguments(_ arguments: [String], key: String, host: String, localHost: String) -> [String] {
        let separator = arguments.firstIndex(of: "--") ?? arguments.endIndex
        let scope = ["--ws", key, "--json"]
        let scoped = Array(arguments[..<separator]) + scope + Array(arguments[separator...])
        guard separator != arguments.endIndex, host != localHost else { return scoped }
        // The layout CLI's remote forwarder appends its scope after `--`, where it becomes
        // harness input. Use the existing run transport and parse the scoped command on its owner.
        return ["run", host, "--", "/bin/sh", "-c", "exec \"$HOME/.smux/bin/sm-session\" \"$@\"", "sm-session"] + scoped
    }

    /// 이 워크스페이스에서 패널 없이 도는(또는 끝난) 세션 — 고르는 상자의 "가져오기" 목록.
    /// 소속은 세션 층이 정한다(세션 cwd가 워크스페이스 폴더 아래인지).
    static func backgroundSessions(workspace: String, host: String?) -> [AgentPickerSession] {
        let key = host.map { workspace + "@" + $0 } ?? workspace
        guard case .success(let data) = runSync(["ls", "--ws", key, "--background", "--json"]),
              let listing = try? JSONDecoder().decode(SessionListing.self, from: data) else { return [] }
        return listing.sessions.filter { $0.pane == nil }.compactMap(\.pickerSession)
    }

    /// 배치 데이터가 없는 워크스페이스용: 폴더 아래에서 패널 없이 도는 세션.
    static func backgroundSessions(underFolder folder: String, host: String? = nil) -> [AgentPickerSession] {
        var args = ["ls", "--json"]
        if let host { args += ["--host", host] }
        guard case .success(let data) = runSync(args),
              let listing = try? JSONDecoder().decode(SessionListing.self, from: data) else { return [] }
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return listing.sessions
            .filter { ($0.cwd == folder || ($0.cwd ?? "").hasPrefix(prefix)) && $0.pane == nil }
            .compactMap(\.pickerSession)
    }

    struct SessionListing: Decodable {
        let sessions: [Row]

        struct Row: Decodable {
            let name: String
            let kind: String?
            let status: String?
            let cwd: String?
            let pane: String?
            let lastActive: Double?

            enum CodingKeys: String, CodingKey {
                case name, kind, status, cwd, pane
                case lastActive = "last_active"
            }

            var pickerSession: AgentPickerSession? {
                guard let engine = AgentEngine(rawValue: kind ?? "") else { return nil }
                let state: AgentPickerSession.Status = switch status {
                case "running": .running
                case "dead": .dead
                default: .ended
                }
                return AgentPickerSession(name: name, engine: engine, status: state,
                                          lastActive: lastActive.map { Date(timeIntervalSince1970: $0) })
            }
        }
    }
}

enum LayoutTerminalLaunch {
    enum Placement {
        case tab
        case split(beside: String, direction: LayoutNode.Direction)
    }

    case shell
    case harness(AgentLaunchSpec)
    case attach(AgentPickerSession)

    func arguments(at placement: Placement, cwd: String) -> [String] {
        var args: [String]
        switch placement {
        case .tab: args = ["tab", "new", "--focus"]
        case .split(let pane, let dir): args = ["split", pane, dir == .row ? "--right" : "--down", "--focus"]
        }
        switch self {
        case .shell:
            // An unbound layout pane is rendered by the app as a plain interactive shell.
            if case .split = placement { args.append("--shell") }
        case .harness(let spec):
            let spawn = SessionLayer.spawnArguments(spec, pane: nil, workingDirectory: cwd)
            args += ["--spawn"] + spawn.dropFirst()
        case .attach(let session):
            args += ["--attach", session.name]
        }
        return args
    }
}

/// 고르는 상자의 모델 목록.
enum AgentModelCatalog {
    /// 실행 파일을 못 읽을 때 상자가 먼저 띄우는 목록.
    static let claudeFallbackOptions: [ClaudeModelOption] = [
        ClaudeModelOption(id: "claude-opus-5-6", displayName: "Claude Opus 5.6"),
        ClaudeModelOption(id: "claude-sonnet-5-6", displayName: "Claude Sonnet 5.6"),
        ClaudeModelOption(id: "claude-fable-5-2", displayName: "Claude Fable 5.2"),
        ClaudeModelOption(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5"),
    ]

    /// Claude 모델은 설치된 claude 실행 파일에서 뽑는다. 실행 파일을 훑느라 느릴 수 있어
    /// 뒤에서 부른다. 상자는 그동안 기본 목록으로 먼저 뜬다.
    static func claude() -> [AgentModelChoice] {
        ClaudeCLIModelDiscovery.discover().map(choice)
    }

    static func claudeFallback() -> [AgentModelChoice] {
        AgentModelCatalog.claudeFallbackOptions.map(choice)
    }

    private static func choice(_ model: ClaudeModelOption) -> AgentModelChoice {
        AgentModelChoice(id: model.id, name: model.displayName, efforts: model.supportedEfforts, defaultEffort: .high)
    }

    /// agy의 모델 id는 effort를 꼬리에 단다(gemini-4-hydrogen-high). 상자는 모델과 effort를 따로 고르므로 같은
    /// 몸통끼리 묶고, id에는 effort 자리를 남겨 열 때 채운다. 꼬리가 effort가 아닌 모델은 그대로 둔다.
    static let agyEffortSlot = "{effort}"
    private static let agyLock = NSLock()
    private static var agyCache: [AgentModelChoice]?

    static func agy(executable: String = NSHomeDirectory() + "/.local/bin/agy") -> [AgentModelChoice] {
        agyLock.lock()
        defer { agyLock.unlock() }
        if let agyCache { return agyCache }
        guard FileManager.default.isExecutableFile(atPath: executable) else { return [] }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["models"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationStatus == 0 else { return [] }
        let models = parseAgyModels(String(decoding: data, as: UTF8.self))
        if !models.isEmpty { agyCache = models }
        return models
    }

    static func agyFallback() -> [AgentModelChoice] {
        parseAgyModels("""
        gemini-4-neon-high\tGemini Neon (High)
        gemini-4-neon-xhigh\tGemini Neon (XHigh)
        gemini-4-neon-medium\tGemini Neon (Medium)
        gemini-4-neon-low\tGemini Neon (Low)
        gemini-4-carbon-medium\tGemini Carbon (Medium)
        gemini-4-carbon-high\tGemini Carbon (High)
        gemini-4-carbon-low\tGemini Carbon (Low)
        gemini-helium-high\tGemini Helium (High)
        gemini-helium-xhigh\tGemini Helium (XHigh)
        gemini-helium-medium\tGemini Helium (Medium)
        gemini-helium-low\tGemini Helium (Low)
        gemini-4-hydrogen-high\tGemini Hydrogen (High)
        gemini-4-hydrogen-xhigh\tGemini Hydrogen (XHigh)
        gemini-4-hydrogen-medium\tGemini Hydrogen (Medium)
        gemini-4-hydrogen-low\tGemini Hydrogen (Low)
        gemini-pro-orchestrator-neon\tOrchestrator (Neon)
        gemini-pro-orchestrator\tOrchestrator (Carbon)
        """)
    }

    /// `agy models`: "id<TAB or 2+ spaces>Display Name (Effort)" per line, after an optional `\r`-delimited spinner.
    static func parseAgyModels(_ text: String) -> [AgentModelChoice] {
        var order: [String] = []
        var names: [String: String] = [:]
        var efforts: [String: [AgentEffort]] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            // Strip spinner carriage-return updates on the first line ("⠋ Fetching...\rgemini-4-neon-high  ...")
            let cleaned = rawLine.split(separator: "\r").last.map(String.init) ?? String(rawLine)
            let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("Fetching") else { continue }
            let id: String
            let display: String
            if let tab = trimmed.firstIndex(of: "\t") {
                id = trimmed[..<tab].trimmingCharacters(in: .whitespaces)
                display = trimmed[trimmed.index(after: tab)...].trimmingCharacters(in: .whitespaces)
            } else if let gap = trimmed.range(of: "  ") {
                id = trimmed[..<gap.lowerBound].trimmingCharacters(in: .whitespaces)
                display = trimmed[gap.upperBound...].trimmingCharacters(in: .whitespaces)
            } else {
                continue
            }
            guard !id.isEmpty, !display.isEmpty, !id.contains(" ") else { continue }
            var key = id, name = display, effort: AgentEffort?
            if let dash = id.lastIndex(of: "-"), let level = AgentEffort(rawValue: String(id[id.index(after: dash)...])) {
                key = String(id[..<dash]) + "-" + agyEffortSlot
                effort = level
                if let paren = display.range(of: " (", options: .backwards) { name = String(display[..<paren.lowerBound]) }
            }
            if names[key] == nil { order.append(key); names[key] = name }
            if let effort { efforts[key, default: []].append(effort) }
        }
        return order.map { key in
            let levels = AgentEffort.allCases.filter { efforts[key, default: []].contains($0) }
            return AgentModelChoice(id: key, name: names[key] ?? key, efforts: levels,
                                    defaultEffort: levels.contains(.high) ? .high : (levels.contains(.medium) ? .medium : levels.first))
        }
    }

    /// Codex 모델은 Codex가 받아 둔 목록(~/.codex/models_cache.json)에서 보이는 것 중
    /// 패밀리별 최신 세대(예: gpt-6.3-astra, gpt-6.2-sol, gpt-6.1-terra, gpt-6-luna)만 priority 순으로 유지한다.
    static func codex(cache: URL = URL(fileURLWithPath: NSHomeDirectory() + "/.codex/models_cache.json")) -> [AgentModelChoice] {
        struct Cache: Decodable {
            struct Model: Decodable {
                struct Level: Decodable { let effort: String }
                let slug: String
                let display_name: String
                let visibility: String?
                let priority: Int?
                let default_reasoning_level: String?
                let supported_reasoning_levels: [Level]?
            }
            let models: [Model]
        }
        guard let data = try? Data(contentsOf: cache),
              let decoded = try? JSONDecoder().decode(Cache.self, from: data) else { return [] }
        let visible = decoded.models
            .filter { ($0.visibility ?? "list") == "list" }
            .sorted { ($0.priority ?? Int.max) < ($1.priority ?? Int.max) }

        // Keep newest version per Codex family (e.g. "gpt-6.3-astra" -> family "astra", ver (6, 3)).
        var newestByFamily: [String: (Int, Int)] = [:]
        var parsed: [(model: Cache.Model, family: String?, version: (Int, Int))] = []
        for model in visible {
            let info = codexFamilyVersion(model.slug)
            parsed.append((model, info?.family, info?.version ?? (0, 0)))
            if let info {
                if let cur = newestByFamily[info.family] {
                    if info.version > cur { newestByFamily[info.family] = info.version }
                } else {
                    newestByFamily[info.family] = info.version
                }
            }
        }
        var seen = Set<String>()
        return parsed.compactMap { entry in
            if let fam = entry.family, newestByFamily[fam].map({ $0 != entry.version }) == true {
                return nil
            }
            guard seen.insert(entry.model.slug).inserted else { return nil }
            return AgentModelChoice(
                id: entry.model.slug,
                name: entry.model.display_name,
                efforts: (entry.model.supported_reasoning_levels ?? []).compactMap { AgentEffort(rawValue: $0.effort) },
                defaultEffort: entry.model.default_reasoning_level.flatMap(AgentEffort.init(rawValue:))
            )
        }
    }

    /// "gpt-6.3-astra" -> ("astra", (6, 3)), "gpt-6-luna" -> ("luna", (6, 0)).
    private static func codexFamilyVersion(_ slug: String) -> (family: String, version: (Int, Int))? {
        let parts = slug.lowercased().split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "gpt" else { return nil }
        let verParts = parts[1].split(separator: ".").compactMap { Int($0) }
        guard !verParts.isEmpty else { return nil }
        let major = verParts[0]
        let minor = verParts.count > 1 ? verParts[1] : 0
        let family = parts.dropFirst(2).joined(separator: "-")
        return (family, (major, minor))
    }
}
