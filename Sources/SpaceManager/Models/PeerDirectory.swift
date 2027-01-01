import AppKit
import Observation
import Foundation

/// peer가 보고하는 에이전트의 상태. 계약(10/31 cld-claude-7)상 값은 이 일곱이 전부다.
/// 모르는 값이 와도 목록 전체를 버리지 않도록 unknown으로 읽는다.
enum PeerState: String, Decodable, Equatable {
    case working, blocked, idle, error, gone, unknown
    case waitingOn = "waiting-on"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PeerState(rawValue: raw) ?? .unknown
    }
}

/// `peer --all --json`의 행 하나 — 에이전트 하나와 그 터미널의 위치(target).
/// 화면은 target만 보고 패널에 잇는다. 그 아래가 tmux(`%12`)인지 Fine(`fine:<UUID>`)인지
/// sm 패널(`sm:<UUID>`)인지는 매칭하는 쪽이 고른다.
struct PeerAgent: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String
    let host: String
    let cwd: String?
    let title: String?
    let target: String
    let state: PeerState
    let reason: String?
    let since: Date
    /// tmux 행에만 있는 위치. sm이 배치의 원본이 되면 쓰지 않는다.
    let group: String?
    let window: Int?
    let pane: Int?
    let waitingOn: String?
    /// sm 세션이면 그 holder 소켓(세션 층이 쥔 에이전트). 없으면 sm 밖(Fine 탭·tmux)에서 도는 에이전트.
    var hold: String? = nil
    /// 이 에이전트를 띄운 쪽(`기기/peer id`).
    var parent: String? = nil
    /// 마지막으로 성공한 목록에 없던 원격 행. 연결이 끊긴 동안 지난 상태를 흐리게 보여 준다.
    var isStale = false

    /// 세션 id는 기기를 넘어 겹치지 않지만, 같은 세션이 두 기기에서 보고되는 일을 막지는 못한다.
    var key: String { host + "/" + id }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, host, cwd, title, target, state, reason, since, group, window, pane, hold, parent
        case waitingOn = "waiting_on"
    }

    init(id: String, name: String, kind: String = "claude", host: String, cwd: String? = nil,
         title: String? = nil, target: String, state: PeerState, reason: String? = nil,
         since: Date, group: String? = nil, window: Int? = nil, pane: Int? = nil,
         waitingOn: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.host = host; self.cwd = cwd
        self.title = title; self.target = target; self.state = state; self.reason = reason
        self.since = since; self.group = group; self.window = window; self.pane = pane
        self.waitingOn = waitingOn
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "claude"
        host = try c.decode(String.self, forKey: .host)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        state = try c.decodeIfPresent(PeerState.self, forKey: .state) ?? .unknown
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        since = Date(timeIntervalSince1970: try c.decodeIfPresent(Double.self, forKey: .since) ?? 0)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        window = try c.decodeIfPresent(Int.self, forKey: .window)
        pane = try c.decodeIfPresent(Int.self, forKey: .pane)
        waitingOn = try c.decodeIfPresent(String.self, forKey: .waitingOn)
        hold = try c.decodeIfPresent(String.self, forKey: .hold)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
    }
}

/// 사이드바에 그리는 상태. SEOL이 손대야 하는 것(막힘·오류)은 Fine 노치와 같은 것이고, 나머지는 peer 상태다.
///
/// 예전에는 "턴이 끝났는데 SEOL이 아직 안 본" 에이전트를 sm이 따로 done으로 올렸다. 노치에는 없는 추측이라
/// 두 앱이 어긋났고, 턴이 끝난 것이 다른 에이전트의 답을 기다리는 것일 수도 있다(SEOL 10/30). 정말 SEOL이
/// 필요한지는 에이전트가 `seol-notch`로 말하고, 그것이 노치와 sm에 같이 뜬다(11/01 SEOL: "완벽 동기화").
enum AgentAttention: Int, Comparable {
    case gone, unknown, idle, waiting, working, error, blocked

    /// 클수록 급하다. 워크스페이스 줄에는 안의 패널 중 가장 급한 것 하나가 올라간다.
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// SEOL이 손대야 하는 상태. 다음 패널로 건너뛰기(⌘J)가 도는 대상이다.
    var needsSEOL: Bool { self == .blocked || self == .error }

    /// peer 상태만으로. 노치가 있으면 PeerDirectory.attention(of:)이 그것을 먼저 본다.
    static func of(_ agent: PeerAgent) -> AgentAttention { of(state: agent.state) }

    static func of(state: PeerState) -> AgentAttention {
        switch state {
        case .blocked: return .blocked
        case .error: return .error
        case .working: return .working
        case .waitingOn: return .waiting
        case .gone: return .gone
        case .unknown: return .unknown
        case .idle: return .idle
        }
    }
}

/// peer의 목록 결과. 원격 실패는 문자열로만 온다.
struct PeerListing: Decodable {
    let peers: [PeerAgent]
    let unreachable: [String]
    /// A stream identifies missing machines. A legacy snapshot only has diagnostic strings.
    let staleHosts: Set<String>?

    enum CodingKeys: String, CodingKey { case peers, unreachable }

    init(peers: [PeerAgent], unreachable: [String] = [], staleHosts: Set<String>? = nil) {
        self.peers = peers
        self.unreachable = unreachable
        self.staleHosts = staleHosts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        peers = try c.decode([PeerAgent].self, forKey: .peers)
        unreachable = (try? c.decodeIfPresent([String].self, forKey: .unreachable)) ?? []
        staleHosts = nil
    }

    static func decode(_ data: Data) throws -> PeerListing {
        try JSONDecoder().decode(PeerListing.self, from: data)
    }
}

/// Terminal tabs read the specific rows they display. A status-only update does not
/// invalidate the other tabs or walk the full list for each pane.
@Observable
private final class PanePeerIndex {
    struct Key: Hashable { let host: String; let name: String }
    @Observable final class Slot {
        var agent: PeerAgent
        init(_ agent: PeerAgent) { self.agent = agent }
    }
    var rows: [Key: Slot] = [:]
    var notices: [AttentionItem] = []

    func update(_ agents: [PeerAgent]) {
        var present = Set<Key>()
        for agent in agents {
            let key = Key(host: agent.host, name: agent.name)
            let first = present.insert(key).inserted
            if let slot = rows[key] {
                // A stopped session can have the same name as its live replacement.
                if !first && slot.agent.state != .gone { continue }
                if slot.agent != agent { slot.agent = agent }
            } else {
                rows[key] = Slot(agent)
            }
        }
        for key in rows.keys where !present.contains(key) { rows[key] = nil }
    }
}

/// Hears every machine's agents as they change (PeerStream). Where peer cannot do that yet, local session files
/// signal changes and periodic snapshots cover the rest. All windows share one reader.
final class PeerDirectory: ObservableObject {
    static let shared = PeerDirectory()

    @Published private(set) var agents: [PeerAgent] = []
    @Published private(set) var unreachable: [String] = []
    /// 노치의 알림 중 SEOL이 손댈 것. 노치가 바뀌면 NotchOwner가 바로 넣어 준다.
    @Published private(set) var notices: [AttentionItem] = []

    private let paneIndex = PanePeerIndex()
    private let sessionWatcher = DirectoryWatcher()
    private var quietReads = 0
    private var changePending = false
    private var nextAllowedRead = Date.distantPast

    func paneAgent(name: String, host: String) -> PeerAgent? {
        paneIndex.rows[.init(host: host, name: name)]?.agent
    }

    static var localSessionPath: String {
        let env = ProcessInfo.processInfo.environment
        let state = env["XDG_STATE_HOME"] ?? NSHomeDirectory() + "/.local/state"
        return (env["PEER_STATE"] ?? state + "/peer") + "/sessions"
    }

    static let interval: TimeInterval = 2
    static let backgroundInterval: TimeInterval = 6
    /// 다음 읽기까지 쉬는 시간: sm이 앞이면 2초, 아니면 6초, 그리고 지난 한 번이 걸린 시간의 다섯 배 중 긴 것.
    static func delay(active: Bool, lastRun: TimeInterval) -> TimeInterval {
        max(active ? interval : backgroundInterval, lastRun * 5)
    }

    static func snapshotDelay(active: Bool, lastRun: TimeInterval, quietReads: Int,
                              watching: Bool, remote: Bool) -> TimeInterval {
        let base = delay(active: active, lastRun: lastRun)
        guard watching && quietReads >= 3 else { return base }
        return max(base, active ? (remote ? 4 : 8) : 12)
    }

    private let command: [String]
    private let watchCommand: [String]?
    private let localHost: String
    private let visibilityID = UUID()
    private var owners = Set<UUID>()
    private var timer: Timer?
    private var visible = false
    private var inFlight = false
    /// peer가 막힘·오류라고 하는 동안(그 상태가 된 시각까지가 한 번) 노치에 그 알림이 있었던 것, 그리고 있다가
    /// 사라진 것. 노치에서 지웠으면 sm에서도 내린다 — 에이전트가 아직 그 상태여도. 노치에 한 번도 오지 않은
    /// 것(맥이 잠든 사이 배달이 빠진 아치 알림 등)은 peer 상태대로 보인다.
    private var noticedEpisodes = Set<String>()
    private var dismissedEpisodes = Set<String>()
    private let queue = DispatchQueue(label: "SpaceManager.PeerDirectory", qos: .utility)

    init(command: [String] = PeerDirectory.defaultCommand, localHost: String = PeerDirectory.readLocalHost(),
         watchCommand: [String]? = nil) {
        self.command = command
        self.watchCommand = watchCommand ?? (command == Self.defaultCommand ? command + ["--watch"] : nil)
        self.localHost = localHost
        sessionWatcher.onPathsChange = { [weak self] paths, rescan in
            guard let self, self.visible, !self.streaming, rescan || paths.contains(where: { $0.hasSuffix(".json") }) else { return }
            if rescan { self.sessionWatcher.start(path: Self.localSessionPath) }
            self.changePending = true
            if !self.inFlight { self.scheduleRead(after: self.nextAllowedRead.timeIntervalSinceNow) }
        }
        // sm을 앞으로 가져오면 뒤에 있던 동안의 6초를 기다리지 않고 바로 한 번 읽는다.
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { [weak self] _ in
            guard let self, self.visible else { return }
            self.refresh()
        }
    }

    private var activation: NSObjectProtocol?

    deinit {
        if let activation { NotificationCenter.default.removeObserver(activation) }
        timer?.invalidate()
    }

    static var defaultCommand: [String] {
        [NSHomeDirectory() + "/.smux/bin/peer", "--all", "--json"]
    }

    /// 바뀐 행만 흘려 주는 같은 목록. 듣는 동안은 목록을 읽지 않는다.
    private var stream: PeerStream?
    private var streaming = false
    private var generation = 0
    private var streamRetry = Date.distantPast
    private var streamStop: DispatchWorkItem?

    private func startStream() -> Bool {
        streamStop?.cancel()
        streamStop = nil
        if streaming { return true }  // includes a scheduled reconnect
        guard let watchCommand, Date() >= streamRetry else { return false }
        return MainActor.assumeIsolated {
            let stream = self.stream ?? PeerStream(command: watchCommand,
                                                   previousHosts: { [weak self] in Set(self?.agents.map(\.host) ?? []) },
                                                   onListing: { [weak self] in self?.apply($0) },
                                                   onUnavailable: { [weak self] in self?.streamEnded() })
            self.stream = stream
            generation += 1  // an older snapshot can still be in flight
            sessionWatcher.stop()
            timer?.invalidate()
            timer = nil
            streaming = true
            stream.start()
            // A synchronous failure has already started the fallback.
            return true
        }
    }

    /// 옛 판이거나 계속 끊긴다: 10분 동안 예전처럼 읽는다.
    private func streamEnded() {
        streaming = false
        streamRetry = Date().addingTimeInterval(600)
        if visible { setVisible(true) }
    }

    /// 창을 잠깐 가렸다 여는 동안은 듣던 것을 그대로 둔다.
    private func stopStreamSoon() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.visible else { return }
            self.streaming = false
            MainActor.assumeIsolated { self.stream?.stop() }
        }
        streamStop?.cancel()
        streamStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    /// peer가 자기 기기를 부르는 이름. 실행 위치 "mac"과 같은 이름이어야 로컬 행을 가른다.
    static func readLocalHost() -> String {
        let file = NSHomeDirectory() + "/.smux/hostname"
        let name = (try? String(contentsOfFile: file, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (name?.isEmpty == false ? name : nil)
            ?? (ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "mac")
    }

    var isLocalHost: (String) -> Bool { { [localHost] in $0 == localHost } }
    var localHostName: String { localHost }

    /// 워크스페이스의 실행 위치는 ssh 별칭(arch, nuc-pet)이고 peer는 기기 이름(arch, nuc)으로 부른다.
    /// `~/.smux/hosts`의 `이름 = 별칭` 줄로 되짚고, 없으면 별칭을 그대로 이름으로 본다.
    func peerHost(forAlias alias: String) -> String {
        hostAliases[alias] ?? alias
    }

    private lazy var hostAliases: [String: String] = {
        let text = (try? String(contentsOfFile: NSHomeDirectory() + "/.smux/hosts", encoding: .utf8)) ?? ""
        var map: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let body = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let parts = body.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { map[parts[1]] = parts[0] }
        }
        return map
    }()

    func start(owner: UUID) {
        let first = owners.isEmpty
        owners.insert(owner)
        guard first else { return }
        AppResourcePolicy.shared.observe(visibilityID) { [weak self] in self?.setVisible($0) }
    }

    func stop(owner: UUID) {
        owners.remove(owner)
        guard owners.isEmpty else { return }
        AppResourcePolicy.shared.removeObserver(visibilityID)
        setVisible(false)
    }

    func setVisible(_ visible: Bool) {
        self.visible = visible
        timer?.invalidate()
        timer = nil
        guard visible else {
            sessionWatcher.stop()
            changePending = false
            if streaming { stopStreamSoon() }
            return
        }
        if startStream() { return }
        quietReads = 0
        if command == Self.defaultCommand { sessionWatcher.start(path: Self.localSessionPath) }
        refresh()
    }

    private func scheduleRead(after delay: TimeInterval) {
        timer?.invalidate()
        let wait = max(0, delay)
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.refresh() }
        timer?.tolerance = min(0.5, wait * 0.15)
    }

    /// 지금 한 번 읽고, 다 읽은 뒤에 다음 번을 잡는다(겹쳐 돌지 않는다).
    func refresh() {
        if visible && startStream() { return }
        guard !inFlight, !streaming else { return }
        inFlight = true
        changePending = false
        timer?.invalidate()
        timer = nil
        let command = command, generation = generation
        queue.async { [weak self] in
            let started = Date()
            let listing = Self.run(command)
            let took = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight = false
                guard generation == self.generation else {
                    if self.visible && !self.streaming { self.refresh() }
                    return
                }
                if let listing {
                    self.quietReads = listing.peers == self.agents && listing.unreachable.isEmpty ? self.quietReads + 1 : 0
                    self.apply(listing)
                } else {
                    self.quietReads = 0
                }
                guard self.visible else { return }
                if !self.sessionWatcher.isWatching && self.command == Self.defaultCommand {
                    self.sessionWatcher.start(path: Self.localSessionPath)
                }
                // Bursts during a read get one trailing update, respecting slow SSH backoff.
                let active = NSApp?.isActive ?? false
                // A busy session directory must not launch peer more often than the old timer.
                let floor = Self.delay(active: active, lastRun: took)
                self.nextAllowedRead = Date().addingTimeInterval(floor)
                let wait = Self.snapshotDelay(active: active, lastRun: took, quietReads: self.quietReads,
                                              watching: self.sessionWatcher.isWatching,
                                              remote: self.agents.contains { $0.host != self.localHost })
                self.scheduleRead(after: self.changePending ? floor : wait)
            }
        }
    }

    /// 구독에서 끊겼거나 첫 응답을 기다리는 기기만 지난 행을 흐리게 남긴다.
    /// 구형 목록은 오류의 기기를 특정할 수 없어 빠진 원격 기기 전체를 보존한다.
    func apply(_ listing: PeerListing, now: Date = Date()) {
        var rows = listing.peers
        var stale = listing.staleHosts ?? []
        if listing.staleHosts == nil && !listing.unreachable.isEmpty {
            let present = Set(rows.map(\.host))
            stale = Set(agents.map(\.host)).subtracting(present)
            stale.remove(localHost)
        }
        if !stale.isEmpty {
            for var row in agents where stale.contains(row.host) {
                row.isStale = true
                rows.append(row)
            }
        }
        if rows != agents {
            paneIndex.update(rows)
            agents = rows
            reconcileEpisodes()
        }
        if listing.unreachable != unreachable { unreachable = listing.unreachable }
    }

    func applyNotch(_ items: [AttentionItem]) {
        let next = items.filter(\.state.needsAttention)
        guard next != notices else { return }
        paneIndex.notices = next
        notices = next
        reconcileEpisodes()
    }

    /// 이 에이전트를 가리키는 노치 알림(여럿이면 가장 최근 것).
    func notice(for agent: PeerAgent) -> AttentionItem? {
        paneIndex.notices.filter { $0.refers(to: agent, localHost: localHost) }.max { $0.updatedAt < $1.updatedAt }
    }

    /// 에이전트가 없는 패널(셸, Quick)이 올린 터미널 알림(TerminalSession.terminalNoticeKey).
    func terminalNotice(for session: TerminalSession) -> AttentionItem? {
        paneIndex.notices.first { $0.key == session.terminalNoticeKey }
    }

    func attention(of agent: PeerAgent) -> AgentAttention {
        if let notice = notice(for: agent) { return notice.state == .error ? .error : .blocked }
        let own = AgentAttention.of(agent)
        if own.needsSEOL, dismissedEpisodes.contains(Self.episode(agent)) { return .idle }
        return own
    }

    private static func episode(_ agent: PeerAgent) -> String { agent.key + "@" + String(agent.since.timeIntervalSince1970) }

    private func reconcileEpisodes() {
        var live = Set<String>()
        for agent in agents where AgentAttention.of(agent).needsSEOL {
            let episode = Self.episode(agent)
            live.insert(episode)
            if notice(for: agent) != nil {
                noticedEpisodes.insert(episode)
            } else if noticedEpisodes.contains(episode), !dismissedEpisodes.contains(episode) {
                dismissedEpisodes.insert(episode)
                objectWillChange.send()
            }
        }
        noticedEpisodes.formIntersection(live)
        dismissedEpisodes.formIntersection(live)
    }

    /// Finder에서 뜬 앱의 PATH에는 ~/.smux/bin과 Homebrew가 없다. peer는 ssh·tmux를 이름으로 부른다.
    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = [NSHomeDirectory() + "/.smux/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        return env
    }

    private static func run(_ command: [String]) -> PeerListing? {
        guard let executable = command.first, FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst())
        process.environment = environment()
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return try? PeerListing.decode(data)
    }
}
