import Foundation

/// 읽기 손잡이 하나에서만 쓰는 줄 모음(읽기 콜백은 한 큐에서 차례로 온다).
final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    func lines(adding chunk: Data) -> [Data] {
        data.append(chunk)
        var lines: [Data] = []
        while let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Data(data[data.startIndex..<newline]))
            data.removeSubrange(data.startIndex...newline)
        }
        return lines
    }
}

/// `peer --all --watch --json`의 한 줄: 한 기기에서 바뀐 것만. 첫 줄과 다시 붙은 뒤의 첫 줄은 reset이고
/// 그 기기의 행 전부를 싣는다. 닿지 않는 기기는 `{"host": …, "down": "이유"}` 한 줄로 온다.
struct PeerChange: Decodable {
    let host: String
    var generation: String?
    var seq: Int?
    var reset: Bool?
    var peers: [PeerAgent]?
    var removed: [String]?
    var down: String?
}

/// 줄을 차례로 받아 지금의 목록을 만든다.
struct PeerRoster {
    enum Outcome { case changed, same, gap }

    private struct Machine { var generation: String; var seq: Int; var rows: [PeerAgent] }
    private var machines: [String: Machine] = [:]
    private var order: [String] = []
    private var down: [String: String] = [:]
    private var pending: Set<String>

    init(previousHosts: Set<String> = []) {
        pending = previousHosts
    }

    /// A machine omitted altogether on reconnect may have been removed from the configuration.
    mutating func finishInitialSnapshot() -> Bool {
        guard !pending.isEmpty else { return false }
        pending.removeAll()
        return true
    }

    var isEmpty: Bool { machines.isEmpty && down.isEmpty }
    var listing: PeerListing {
        PeerListing(peers: order.flatMap { down[$0] == nil ? machines[$0]?.rows ?? [] : [] },
                    unreachable: order.compactMap { down[$0] }, staleHosts: pending.union(down.keys))
    }

    /// gap: 빠진 줄이 있다. 처음부터 다시 받아야 한다.
    mutating func take(_ change: PeerChange) -> Outcome {
        pending.remove(change.host)
        if !order.contains(change.host) { order.append(change.host) }
        if let reason = change.down {
            defer { down[change.host] = reason }
            return down[change.host] == reason ? .same : .changed
        }
        guard let generation = change.generation, let seq = change.seq else { return .gap }
        if change.reset == true {
            down[change.host] = nil
            machines[change.host] = Machine(generation: generation, seq: seq, rows: change.peers ?? [])
            return .changed
        }
        guard down[change.host] == nil, var machine = machines[change.host], machine.generation == generation,
              machine.seq < Int.max, machine.seq + 1 == seq else { return .gap }
        machine.seq = seq
        let before = machine.rows
        if let removed = change.removed, !removed.isEmpty {
            let gone = Set(removed)
            machine.rows.removeAll { gone.contains($0.id) }
        }
        for peer in change.peers ?? [] {
            if let at = machine.rows.firstIndex(where: { $0.id == peer.id }) { machine.rows[at] = peer } else { machine.rows.append(peer) }
        }
        machines[change.host] = machine
        return machine.rows != before ? .changed : .same
    }
}

/// 모든 기기의 에이전트를 프로세스 하나로 듣는다. 전에는 sm이 보이는 동안 몇 초마다 `peer --all --json`을 새로 띄워
/// 기기마다 목록 전체를 다시 만들게 했다(01/01).
@MainActor
final class PeerStream {
    private let command: [String]
    private let previousHosts: () -> Set<String>
    private let onListing: (PeerListing) -> Void
    /// 이 기기의 peer가 아직 --watch를 모르거나 계속 끊긴다. 부르는 쪽이 예전처럼 읽는다.
    private let onUnavailable: () -> Void
    private var process: Process?
    private var roster = PeerRoster()
    private var publish: DispatchWorkItem?
    private var silence: DispatchWorkItem?
    private var initialSnapshot: DispatchWorkItem?
    private var deadlines: [String: DispatchTime] = [:]
    private var started = DispatchTime.now()
    private var attempt = 0
    /// 20초마다 빈 줄이라도 온다.
    static let silenceLimit: TimeInterval = 50
    static let firstLineLimit: TimeInterval = 12
    // Older remote peers are polled every 45 seconds. Allow the RPC time as well.
    private let hostLimit: TimeInterval
    private let retryDelay: TimeInterval

    init(command: [String], previousHosts: @escaping () -> Set<String> = { [] },
         hostLimit: TimeInterval = 65, retryDelay: TimeInterval = 1,
         onListing: @escaping (PeerListing) -> Void, onUnavailable: @escaping () -> Void) {
        self.command = command
        self.previousHosts = previousHosts
        self.hostLimit = hostLimit
        self.retryDelay = retryDelay
        self.onListing = onListing
        self.onUnavailable = onUnavailable
    }

    var isRunning: Bool { process != nil }

    func start() {
        guard process == nil else { return }
        guard let executable = command.first, FileManager.default.isExecutableFile(atPath: executable) else {
            return onUnavailable()
        }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst())
        process.environment = PeerDirectory.environment()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let pending = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            // 목록 하나는 수백 KB일 수 있다. 푸는 일은 메인 밖에서 한다.
            let changes = pending.lines(adding: chunk).map { try? JSONDecoder().decode(PeerChange.self, from: $0) }
            guard !changes.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(changes, from: process) } }
        }
        process.terminationHandler = { [weak self] source in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(source) } }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            onUnavailable()
            return
        }
        self.process = process
        started = .now()
        roster = PeerRoster(previousHosts: previousHosts())
        let finish = DispatchWorkItem { [weak self] in
            guard let self, self.process === process, !self.roster.isEmpty else { return }
            if self.roster.finishInitialSnapshot() { self.schedulePublish() }
        }
        initialSnapshot = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstLineLimit, execute: finish)
        expectLine(within: Self.firstLineLimit)
    }

    func stop() {
        attempt = 0
        close()
    }

    private func close() {
        let running = process
        process = nil
        publish?.cancel()
        publish = nil
        silence?.cancel()
        silence = nil
        initialSnapshot?.cancel()
        initialSnapshot = nil
        deadlines.removeAll()
        (running?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        if let running, running.isRunning { running.terminate() }
    }

    private func take(_ changes: [PeerChange?], from source: Process) {
        guard process === source else { return }
        for change in changes {
            guard let change else { return ended(source) }
            switch roster.take(change) {
            case .gap: return ended(source)
            case .same: break
            case .changed: schedulePublish()
            }
            deadlines[change.host] = change.down == nil ? .now() + hostLimit : nil
        }
        // One good reset followed by EOF is a failed stream too. Require a sustained connection.
        if DispatchTime.now() >= started + Self.firstLineLimit { attempt = 0 }
        expectLine(within: Self.silenceLimit)
    }

    /// 여러 에이전트가 한꺼번에 바뀌어도 화면은 한 번만 다시 그린다.
    private func schedulePublish() {
        guard publish == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.process != nil else { return }
            self.publish = nil
            self.onListing(self.roster.listing)
        }
        publish = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func expectLine(within limit: TimeInterval) {
        silence?.cancel()
        let source = process
        let work = DispatchWorkItem { [weak self] in
            guard let self, let source else { return }
            self.ended(source)
        }
        silence = work
        // One healthy sender must not keep a silent machine's rows live indefinitely.
        let global = DispatchTime.now() + limit
        DispatchQueue.main.asyncAfter(deadline: min(global, deadlines.values.min() ?? global), execute: work)
    }

    private func ended(_ source: Process) {
        guard process === source else { return }
        let heard = !roster.isEmpty
        close()
        attempt += 1
        // 한 줄도 못 받았으면 이 판에는 없는 기능이다. 받다가 끊겼으면 곧 다시 붙는다.
        guard heard, attempt < 4 else { attempt = 0; return onUnavailable() }
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay * Double(attempt)) { [weak self] in
            guard let self, self.process == nil, self.attempt > 0 else { return }
            self.start()
        }
    }
}
