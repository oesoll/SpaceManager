import AppKit
import Foundation
import GhosttyTerminal

/// 세션 층의 세션을 보이는 패널의 무대 감독(SEOL 11/01, `~/cld/agent-relay/briefs/sleep-wake-ux.md`).
///
/// 잠들거나 멈춘 세션의 패널은 빈 화면이 아니라 마지막 화면 위에 어두운 막을 얹어 보인다. 보면 깨기 시작하고
/// (세션 층은 attach가 열리면 깨운다), 깨는 동안 막이 숨쉬며, 새 attach가 화면을 다 채우고 조용해지면 막과
/// 장면을 함께 걷어 그 자리에서 입력을 받는다. Claude가 다시 뜨며 화면을 채우는 순간은 보이지 않는다.
///
/// 그리는 것은 공용 패키지의 `GhosttySessionStage`가 하고, 이 감독은 세션 층의 상태 스트림
/// (`sm-session state NAME@HOST --watch --json`: asleep|stopped|waking|ready|tmux|gone)을 보고 언제 얼리고
/// 깔고 걷을지를 정한다. attach는 `--no-screen`으로 띄운다 — 마지막 화면은 앱이 그린다.
@MainActor
final class SessionStageDirector {
    /// 끄는 길: `defaults write com.spacemanager.app sessionStage -bool NO` → 예전처럼 attach 표면을 바로 보인다.
    static var enabled: Bool { UserDefaults.standard.object(forKey: "sessionStage") as? Bool ?? true }

    let stage = GhosttySessionStage(frame: .zero)
    let target: String
    /// 새 attach 표면을 만든다(TerminalSession.makeTerminal, `--no-screen`).
    var makeSurface: () -> GhosttyTerminalView
    /// 지금 입력을 받는 표면이 바뀌었다(TerminalSession.terminalView를 맞춘다).
    var onLiveChange: (GhosttyTerminalView?) -> Void = { _ in }
    /// 다시 붙는 중인가(재연결 배지).
    var onReconnecting: (Bool) -> Void = { _ in }
    /// 시험에서 세션 층 대신.
    var sessionLayer = SessionLayer.executable

    private(set) var state: String?
    private(set) var isActive = false
    private let launchID = UUID()
    private enum ColdLaunch { case waiting, starting, finished }
    private var coldLaunch = ColdLaunch.finished
    private(set) var isPresented = true
    private var watcher: Process?
    /// 기기 하나의 상태 스트림을 나눠 쓰는 구독(SessionStateHub). 옛 세션 층이면 nil이고 패널이 따로 듣는다.
    private var subscription: UUID?
    private var watchesAlone = false
    private var watchRestart: DispatchWorkItem?
    private var watchAttempt = 0
    private var reconnect: DispatchWorkItem?
    private var reconnectAttempt = 0
    private var isRecovering = false
    private var provisionalLayer: NSKeyValueObservation?
    private var presentation: Task<Void, Never>?
    private var reconnectDeadline: TimeInterval?
    private var lastReveal: TimeInterval?
    private var snapshotTimeout: DispatchWorkItem?
    private var awaitingKey = false
    private var screenRequest: UUID?
    private var screenReader: Process?
    private var watchGeneration = UUID()
    /// 일부러 내린 attach(멈춤·가려짐) — 그 끝남은 끊김이 아니다.
    /// 일부러 끝낸 표면. 약한 참조다 — 주소(ObjectIdentifier)로 들고 있으면 끝남이 끝내 오지 않은 표면의 주소를
    /// 새 표면이 물려받아, 진짜 끊김이 '일부러 끝냄'으로 보여 다시 붙지 않았다(11/04 flat ops-lead, sm-ghostty 진단).
    private let endedOnPurpose = NSHashTable<GhosttyTerminalView>.weakObjects()

    init(target: String, makeSurface: @escaping () -> GhosttyTerminalView) {
        self.target = target
        self.makeSurface = makeSurface
        stage.onKeyWhileResting = { [weak self] in self?.wakeByKey() }
        stage.onReveal = { [weak self] in
            guard let self else { return }
            self.finishColdLaunch()
            self.lastReveal = ProcessInfo.processInfo.systemUptime
            self.stage.caption = nil
            if self.isRecovering {
                self.onLiveChange(self.stage.live)
                self.finishRecovery()
            }
        }
    }

    // MARK: 패널이 보이고 가려질 때

    /// 패널이 보이기 시작했다(처음, 또는 가려졌다 다시). 상태를 받으면 무엇을 보일지 정한다.
    func begin() {
        guard !isActive, isPresented else { return }
        isActive = true
        coldLaunch = .waiting
        state = nil
        // The stage can now own focus/keys while state and the first frame are
        // pending. Do not replace a parked frame.
        // Start the edge light before the state/SSH round trip. It can finish
        // over a live surface; neither input nor reveal waits on decoration.
        if stage.isCovered { stage.setLook(.waking) }
        else { stage.freeze(look: .waking) }
        let generation = watchGeneration
        Self.pathQueue.async { [weak self] in
            _ = UserShellEnvironment.path // one login shell for the app, never wait for it on main
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive, self.watchGeneration == generation else { return }
                self.watch()
            }
        }
    }

    private static let pathQueue = DispatchQueue(label: "sm.attach.environment", qos: .userInitiated)

    func setPresented(_ shown: Bool) {
        guard isPresented != shown else { return }
        isPresented = shown
        stage.isShown = shown
        // Keep a working viewer. A failed connection in a hidden tab must
        // neither keep retrying nor wake an agent while nobody is looking.
        if !shown {
            if coldLaunch != .finished || isRecovering || (stage.isCovered && stage.live != nil) { park() }
        } else if isActive {
            reviveIfDead()
            if !isRecovering, stage.live == nil, state == "ready" || state == "tmux" || state == "waking" {
                open()
            }
        }
    }

    private func finishColdLaunch() {
        guard coldLaunch != .finished else { return }
        coldLaunch = .finished
        VisiblePaneStarts.shared.finish(launchID)
    }

    /// State events still run in order. Before admission, the latest requested
    /// action replaces the old one (e.g. ready overtook a pending snapshot).
    private func admitColdLaunch(_ action: @escaping (SessionStageDirector) -> Void) -> Bool {
        guard coldLaunch == .waiting else { return true }
        VisiblePaneStarts.shared.enqueue(launchID, host: Self.split(target).host) { [weak self, launchID] in
            guard let self else { VisiblePaneStarts.shared.finish(launchID); return }
            self.coldLaunch = .starting
            action(self)
        }
        return false
    }

    /// 오래 가려졌다: attach를 내리고 마지막 화면을 장면으로 남긴다(세션 층이 그 워크스페이스를 재울 수 있게).
    /// 다시 보이면 그 장면 아래에 새 attach를 깔고, 조용해지면 걷는다 — 다시 붙는 순간이 보이지 않는다.
    func park() {
        guard isActive else { return }
        isActive = false
        finishColdLaunch()
        stopWatch()
        finishRecovery()
        provisionalLayer = nil
        if stage.isCovered, stage.live != nil {
            // The initial surface may still have a deferred Ghostty launch and
            // no PID to signal. Discard it rather than preserving it as a scene.
            stage.cancelAttach()
        } else if let live = stage.live { endOnPurpose(live) }
        stage.freeze(look: .clear)
        stage.caption = nil
        cancelScreenRead()
        onLiveChange(nil)
        state = nil
    }

    /// 패널을 닫았다.
    func end() {
        isActive = false
        finishColdLaunch()
        stopWatch()
        finishRecovery()
        cancelScreenRead()
        awaitingKey = false
        provisionalLayer = nil
        stage.clear()
        onLiveChange(nil)
        state = nil
    }

    // MARK: 상태

    func apply(_ next: String) {
        guard isActive else { return }
        let previous = state
        state = next
        if next != previous { cancelScreenRead() }
        // A deliberate stop wins over transport loss, including when there is no
        // candidate yet. A repeated stopped row while waking by key is not a new stop.
        let resting = awaitingKey && (next == "stopped" || next == "asleep")
        if previous == next && (next == "gone" || resting) { return }
        if next == "gone" || resting || (next == "stopped" && previous != nil && next != previous) {
            rest(gone: next == "gone")
            return
        }
        if next == "ready" || next == "tmux" || next == "waking" { awaitingKey = false }
        reviveIfDead()
        guard isActive else { return }
        if isRecovering {
            // A heartbeat cannot bypass backoff or restart a pending handoff.
            if next == "waking" { cancelPresentation() }
            if next == "ready" || next == "tmux" { presentWhenReady() }
            return
        }
        switch next {
        case "ready", "tmux":
            if stage.live == nil { open() }
            else { presentWhenReady() }
        case "waking":
            cancelPresentation()
            stage.caption = nil
            stage.setLook(.waking)
            if stage.live == nil { open() }
        case "asleep", "stopped":
            if previous == nil || stage.live == nil && !stage.isCovered {
                // 처음 본다: 마지막 화면부터. 보는 것이 곧 깨우기다(세션 층은 attach가 열리면 깨운다).
                showLastScreen { [weak self] in
                    guard let self else { return }
                    self.stage.setLook(.waking)
                    self.open()
                }
            } else if next != previous, stage.live != nil, !stage.isCovered || stage.look == .waking {
                // 보는 중에 누가 멈췄다(쿼타): 그 화면을 얼리고 키를 기다린다. 저절로 깨우지 않는다.
                rest(gone: false)
            }
        default:
            break
        }
    }

    private func rest(gone: Bool) {
        awaitingKey = !gone
        finishRecovery()
        provisionalLayer = nil
        if let live = stage.live { endOnPurpose(live) }
        if stage.isCovered && stage.scene != nil { stage.cancelAttach() }
        else { stage.freeze(look: .dimmed) }
        onLiveChange(nil)
        stage.caption = gone ? "세션이 없습니다" : "멈춤 · 아무 키나 누르면 이어서"
        if gone, !stage.hasFrame { showLastScreen { [weak self] in self?.finishColdLaunch() } }
        else { finishColdLaunch() }
    }

    /// 멈춘 세션의 막 아래에서 키를 눌렀다 — 깨운다(키는 무대가 붙잡았다가 걷힐 때 넘긴다).
    private func wakeByKey() {
        guard isActive, isPresented, state != "gone" else { return }
        awaitingKey = false
        stage.caption = nil
        stage.setLook(.waking)
        if stage.live == nil { open() }
    }

    // MARK: attach 표면

    /// 새 attach를 장면 아래에 깐다. 세션이 쓸 수 있는 상태면 조용해지는 대로 걷는다.
    private func open() {
        guard isActive, isPresented, stage.live == nil, !awaitingKey else { return }
        guard admitColdLaunch({ $0.open() }) else { return }
        let view = makeSurface()
        stage.attach(view)
        // Ghostty replaces NSViewBackingLayer with an IOSurfaceLayer after
        // sizing. The replacement does not inherit alphaValue or layer opacity.
        // Keep drawing, but hide both layers until the handoff.
        provisionalLayer = view.observe(\.layer, options: [.initial, .new]) { _, change in
            guard let layer = change.newValue ?? nil else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 0
            CATransaction.commit()
        }
        if view.failedToStart { surfaceExited(view); return }
        if !isRecovering { onLiveChange(view) }
        presentWhenReady()
    }

    /// 표면의 자식(attach)이 끝났다.
    func surfaceExited(_ view: GhosttyTerminalView) {
        if endedOnPurpose.contains(view) { endedOnPurpose.remove(view); return }
        guard isActive, view === stage.live else { return }
        finishColdLaunch()
        cancelPresentation()
        provisionalLayer = nil
        if !isPresented { park(); return }
        // 밖에서 끊겼다(ssh — 맥이 잠들었거나 연결이 오래 조용했다, 강제 종료). 마지막 화면을 얼리고 깨울 때와
        // 같은 "연결 중" 모습으로 둔 채 다시 붙는다(SEOL 11/01). 세션 층의 attach는 세션이 멈추거나 잠들어도
        // 끝나지 않으므로, 끝났다면 다시 붙는 것이 맞다. 끊긴 동안은 세션 층에 물을 수 없어 이 상태는 앱이 정한다.
        if stage.isCovered && stage.scene == nil {
            stage.cancelAttach()
            stage.setLook(.waking)
        } else {
            stage.freeze(look: .waking)
        }
        stage.caption = nil // AgentTerminalView presents the transport status in both themes.
        onLiveChange(nil)
        if !isRecovering {
            isRecovering = true
            onReconnecting(true)
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        if let lastReveal, uptime - lastReveal >= 30 { reconnectAttempt = 0 }
        lastReveal = nil
        let delay = reconnectAttempt == 0 && isLocal ? 0.1 :
            ReconnectPolicy.delay(attempt: reconnectAttempt, connectedFor: 0)
        reconnectAttempt += 1
        scheduleReconnect(after: delay)
    }

    /// 붙어 있다고 여긴 표면의 attach가 실은 끝났다: 끝남 알림이 오지 않았거나(가려진 탭에서), 일부러 내린 것으로
    /// 적힌 채 남았다. 그러면 `stage.live`가 비지 않아 상태가 ready여도 다시 붙지 않고, 패널이 끊긴 채 멈췄다
    /// (11/04 flat ops-lead). 상태 줄(변할 때, 그리고 20초마다 오는 하트비트)마다 libghostty에 직접 묻는다.
    private func reviveIfDead() {
        guard let live = stage.live, live.processHasExited || live.failedToStart else { return }
        endedOnPurpose.remove(live)
        surfaceExited(live)
    }

    /// Retry only an actual transport failure; a dimmed stopped pane waits for a key.
    func reconnectNow() {
        reviveIfDead()
        guard isActive, isRecovering, stage.live == nil else { return }
        scheduleReconnect(after: 0)
    }

    func systemDidWake() {
        guard isActive else { return }
        reviveIfDead()
        guard isPresented, isRecovering, stage.live == nil, reconnect != nil else { return }
        scheduleReconnect(after: isLocal ? 0.1 : 0.5)
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        let deadline = ProcessInfo.processInfo.systemUptime + delay
        if let reconnectDeadline, reconnectDeadline <= deadline { return }
        cancelReconnect()
        reconnectDeadline = deadline
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconnect = nil
            self.reconnectDeadline = nil
            guard self.isActive, self.isRecovering, self.stage.live == nil else { return }
            self.open()
        }
        reconnect = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelReconnect() {
        reconnect?.cancel()
        reconnect = nil
        reconnectDeadline = nil
    }

    private func finishRecovery() {
        cancelReconnect()
        cancelPresentation()
        guard isRecovering else { return }
        isRecovering = false
        onReconnecting(false)
    }

    private var isLocal: Bool { Self.split(target).host == PeerDirectory.shared.localHostName }

    private func cancelPresentation() {
        presentation?.cancel()
        presentation = nil
        stage.live?.cancelPresentation()
        stage.scene?.layer?.removeAnimation(forKey: "sm.handoff")
    }

    /// First attach, return from parking and a replacement transport use the same gate.
    /// A state heartbeat only tells us the agent is ready, not that SSH has painted.
    private func presentWhenReady() {
        guard presentation == nil, isPresented, stage.isCovered, let view = stage.live,
              state == "ready" || state == "tmux" else { return }
        let previous = stage.scene.flatMap { TerminalFrameGate.Frame.read($0) }
        presentation = TerminalFrameGate.observe(view, previous: previous,
            timeout: ReconnectPolicy.blankPatience(local: isLocal)) { [weak self, weak view] result in
            guard let self, let view, self.stage.live === view else { return }
            if result == .exited { self.surfaceExited(view); return }
            self.handoff(view, result: result)
        }
    }

    /// A matching grid can switch immediately. With a changed grid, soften the
    /// outgoing ink while Metal paints, then restore full contrast on the new
    /// surface. The two text grids are never composited on top of one another.
    private func handoff(_ view: GhosttyTerminalView, result: TerminalFrameGate.Decision) {
        let animate = result == .changed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let from: Float = stage.scene == nil ? 0 : 0.68
        if animate, let old = stage.scene {
            Self.fade(old, from: 1, to: from, duration: 0.05)
        }
        let reveal = { [weak self, weak view] in
            guard let self, let view, self.stage.live === view, self.stage.isCovered,
                  self.isPresented, self.presentation != nil else { return }
            if view.processHasExited || view.failedToStart { self.surfaceExited(view); return }
            self.presentation = nil
            let window = self.stage.window
            let previous = window?.firstResponder
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.provisionalLayer = nil
            self.stage.reveal()
            if animate { Self.fade(view, from: from, to: 1, duration: 0.13) }
            CATransaction.commit()
            if let previous, previous !== self.stage, window?.firstResponder === view {
                window?.makeFirstResponder(previous)
            }
        }
        if result == .changed && stage.scene != nil { view.prepareForPresentation(reveal) }
        else { reveal() }
    }

    private static func fade(_ view: GhosttyTerminalView, from: Float, to: Float, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        if to < from {
            animation.isRemovedOnCompletion = false
            animation.fillMode = .forwards
        }
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer?.add(animation, forKey: "sm.handoff")
    }

    private func endOnPurpose(_ view: GhosttyTerminalView) {
        endedOnPurpose.add(view)
        view.endProcess()
    }

    // MARK: 마지막 화면

    private func cancelScreenRead() {
        snapshotTimeout?.cancel()
        snapshotTimeout = nil
        screenRequest = nil
        guard let process = screenReader else { return }
        screenReader = nil
        if process.isRunning {
            // `sm-session screen NAME@HOST` may be waiting on its ssh child.
            let pid = process.processIdentifier
            if pid > 0, getpgid(pid) == pid { kill(-pid, SIGTERM) }
            else { process.terminate() }
        }
    }

    /// 장면이 없으면 세션 층이 남긴 마지막 화면을 깐다(없으면 빈 바탕 위의 막). 그다음 `then`.
    private func showLastScreen(then: @escaping () -> Void) {
        guard screenRequest == nil else { return }
        guard admitColdLaunch({ $0.showLastScreen(then: then) }) else { return }
        guard !stage.hasFrame else {
            stage.freeze(look: .dimmed)
            then()
            return
        }
        let request = UUID()
        screenRequest = request
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: sessionLayer)
        process.arguments = ["screen", target]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = UserShellEnvironment.path
        process.environment = environment
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() }
        catch {
            screenRequest = nil
            stage.freeze(look: .dimmed)
            then()
            return
        }
        screenReader = process
        // A historical screenshot is optional. A slow screen SSH connection
        // must not hold the new interactive attachment behind it indefinitely.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.screenRequest == request, self.isActive else { return }
            self.cancelScreenRead()
            then()
        }
        snapshotTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: timeout)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isActive, self.screenRequest == request else { return }
                    self.screenReader = nil
                    self.cancelScreenRead()
                    guard self.stage.live == nil else { return }
                    if process.terminationStatus == 0, !data.isEmpty, !self.stage.hasFrame {
                        self.stage.freeze(replaying: data, look: .dimmed)
                    } else {
                        self.stage.freeze(look: .dimmed)
                    }
                    then()
                }
            }
        }
    }

    // MARK: 상태 스트림

    private func watch() {
        stopWatch()
        guard !watchesAlone else { return watchAlone() }
        let (name, host) = Self.split(target)
        let hub = SessionStateHub.shared(host: host, executable: sessionLayer)
        let generation = watchGeneration
        subscription = hub.subscribe(name, onState: { [weak self] state in
            guard let self, self.watchGeneration == generation else { return }
            self.apply(state)
        }, onUnsupported: { [weak self] in
            guard let self, self.watchGeneration == generation else { return }
            self.subscription = nil
            self.watchesAlone = true
            if self.isActive { self.watchAlone() }
        })
    }

    static func split(_ target: String) -> (name: String, host: String) {
        guard let at = target.lastIndex(of: "@") else { return (target, PeerDirectory.shared.localHostName) }
        return (String(target[..<at]), String(target[target.index(after: at)...]))
    }

    /// 이 패널만의 감시 — `state -`를 모르는 옛 세션 층에서만 쓴다.
    private func watchAlone() {
        var heardAny = false
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sessionLayer)
        process.arguments = ["state", target, "--watch", "--json"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = UserShellEnvironment.path
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let pending = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            for line in pending.lines(adding: chunk) {
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let state = object["state"] as? String else { continue }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.watcher === process else { return }
                        heardAny = true
                        self.watchAttempt = 0
                        self.apply(state)
                    }
                }
            }
        }
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            // ssh가 끊기는 등으로 스트림이 끝났다. 보이는 동안이면 다시 듣는다.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isActive, self.watcher === process else { return }
                    // 상태를 하나도 못 받았다: 이 기기의 세션 층이 상태 스트림을 모른다(옛 판). 예전처럼 바로 붙어 보인다.
                    self.watcher = nil
                    if !heardAny, status == 2, self.state == nil {
                        self.apply("ready")
                        return
                    }
                    self.retryWatch()
                }
            }
        }
        do {
            try process.run()
        } catch {
            // 세션 층을 띄우지 못했다(배포 중에 파일이 잠깐 없었다 등). 보이는 동안 다시 시도한다 — 그냥 돌아가면
            // 켜진 채로 아무것도 듣지 않아, 패널이 앱을 다시 켤 때까지 텅 빈 채였다(11/01 sm-front 워크스페이스).
            output.fileHandleForReading.readabilityHandler = nil
            retryWatch()
            return
        }
        watcher = process
    }

    private func retryWatch() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.watcher == nil else { return }
            self.watchAlone()
        }
        watchRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ReconnectPolicy.watchDelay(attempt: watchAttempt), execute: work)
        watchAttempt += 1
    }

    private func stopWatch() {
        watchAttempt = 0
        watchGeneration = UUID()
        if let subscription {
            let (name, host) = Self.split(target)
            SessionStateHub.shared(host: host, executable: sessionLayer).unsubscribe(name, subscription)
            self.subscription = nil
        }
        watchRestart?.cancel()
        watchRestart = nil
        if let watcher, watcher.isRunning { watcher.terminate() }
        watcher = nil
    }

    /// 읽기 손잡이 하나에서만 쓰는 줄 모음(읽기 콜백은 한 큐에서 차례로 온다).
    private final class LineBuffer: @unchecked Sendable {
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

    deinit {
        presentation?.cancel()
        snapshotTimeout?.cancel()
        let id = launchID
        DispatchQueue.main.async { VisiblePaneStarts.shared.finish(id) }
    }
}
