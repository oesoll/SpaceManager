import Foundation

/// Handles persistence of workspaces to disk
class WorkspaceStorage: ObservableObject {
    static let shared = WorkspaceStorage()

    private let fileManager = FileManager.default
    private let decoder: JSONDecoder
    private let windowWriter = DispatchQueue(label: "SpaceManager.WindowStateWriter")
    private var pendingSelectionSave: DispatchWorkItem?

    /// 레거시 마이그레이션 입력 전용 (읽기 전용) — 워크스페이스의 실소유는 창별 WindowState.
    @Published var workspaces: [Workspace] = []
    @Published var windowStates: [WindowState] = []
    private var claimedWindowStateIds: Set<UUID> = []

    /// Base directory for storage
    private var storageDirectory: URL {
        let homeDir = fileManager.homeDirectoryForCurrentUser
        return homeDir.appendingPathComponent(".space-manager")
    }

    /// Legacy directory for migration
    private var legacyStorageDirectory: URL {
        let homeDir = fileManager.homeDirectoryForCurrentUser
        return homeDir.appendingPathComponent(".workspace-manager")
    }

    /// Path to workspaces file
    private var workspacesFile: URL {
        storageDirectory.appendingPathComponent("workspaces.json")
    }

    private var windowStatesFile: URL {
        storageDirectory.appendingPathComponent("window-states.json")
    }

    private init() {
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        ensureStorageDirectoryExists()
        loadWorkspaces()
        loadWindowStates()
        // models.json·agent-states.json은 더 이상 로드하지 않는다 (파일은 남겨둠 — 롤백 안전)
    }

    private func ensureStorageDirectoryExists() {
        do {
            if fileManager.fileExists(atPath: legacyStorageDirectory.path),
               !fileManager.fileExists(atPath: storageDirectory.path) {
                try fileManager.moveItem(at: legacyStorageDirectory, to: storageDirectory)
            }
            try fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        } catch {
            print("Warning: Could not create storage directory: \(error)")
        }
    }

    /// Load all workspaces from disk
    func loadWorkspaces() {
        guard fileManager.fileExists(atPath: workspacesFile.path) else {
            workspaces = []
            return
        }

        do {
            let data = try Data(contentsOf: workspacesFile)
            workspaces = try decoder.decode([Workspace].self, from: data)
        } catch {
            print("Error loading workspaces: \(error)")
            workspaces = []
        }
    }

    // MARK: - Window State Persistence

    func loadWindowStates() {
        guard fileManager.fileExists(atPath: windowStatesFile.path) else {
            windowStates = []
            return
        }
        do {
            let data = try Data(contentsOf: windowStatesFile)
            let decoded = try decoder.decode([WindowState].self, from: data)
            // Quick 창은 없앴다(11/15). 그 창의 상태는 복원할 것이 없으므로 버린다.
            windowStates = decoded.filter(\.isWorkspaceWindow)
            if windowStates.count != decoded.count { saveWindowStates() }
        } catch {
            print("Error loading window states: \(error)")
            windowStates = []
        }
    }

    func saveWindowStates() {
        pendingSelectionSave?.cancel()
        pendingSelectionSave = nil
        let snapshot = windowStates
        let file = windowStatesFile
        windowWriter.sync { Self.writeWindowStates(snapshot, to: file) }
    }

    private func scheduleSelectionSave() {
        pendingSelectionSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSelectionSave = nil
            let snapshot = self.windowStates
            let file = self.windowStatesFile
            self.windowWriter.async { Self.writeWindowStates(snapshot, to: file) }
        }
        pendingSelectionSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private static func writeWindowStates(_ snapshot: [WindowState], to file: URL) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: file, options: .atomic)
        } catch {
            print("Error saving window states: \(error)")
        }
    }

    /// scene에 보존된 ID로 자기 상태만 claim한다. 복원 창의 생성 순서와 무관하다.
    func claimWindowState(id: UUID) -> WindowState? {
        guard var state = Self.exactUnclaimedState(
            id: id,
            states: windowStates,
            claimedIDs: claimedWindowStateIds
        ) else { return nil }
        markClaimed(state.id)
        if state.closedAt != nil, let index = windowStates.firstIndex(where: { $0.id == id }) {
            state.closedAt = nil
            windowStates[index] = state
            saveWindowStates()
        }
        return state
    }

    /// 저장 배열 순서에 의존하지 않는 claim 핵심. 디스크를 건드리지 않고
    /// 창 정체성 회귀를 테스트할 수 있게 순수 함수로 둔다.
    static func exactUnclaimedState(
        id: UUID,
        states: [WindowState],
        claimedIDs: Set<UUID>
    ) -> WindowState? {
        guard !claimedIDs.contains(id) else { return nil }
        return states.first { $0.id == id }
    }

    /// scene value가 없던 구 버전 상태의 1회 migration 경로. 새 복원 경로는 ID claim만 쓴다.
    func claimNextWindowState() -> WindowState? {
        // 떠 있던 창이 먼저다. 그런 창이 없으면(마지막 창을 닫고 끈 경우) 가장 늦게 닫은 창을 돌려준다.
        guard let state = windowStates.first(where: {
            !claimedWindowStateIds.contains($0.id)
                && !Self.isDiscardableEmptyWorkspaceState($0)
                && $0.closedAt == nil
        }) else {
            return claimLastClosedWindowState()
        }
        markClaimed(state.id)
        return state
    }

    // MARK: - Closed windows

    /// 닫은 창을 몇 개까지 기억하는가. 넘치면 오래된 것부터 버린다.
    static let closedWindowLimit = 5

    /// 창을 닫는다. 워크스페이스가 있는 창은 지우지 않고 닫은 때만 적어 둔다 — 창을 닫았다고 사이드바 목록을
    /// 잃지 않게. 빈 창은 남길 것이 없으니 지운다.
    func closeWindowState(id: UUID, now: Date = Date()) {
        claimedWindowStateIds.remove(id)
        windowStates = Self.closing(id: id, states: windowStates, now: now)
        saveWindowStates()
    }

    static func closing(id: UUID, states: [WindowState], now: Date,
                        limit: Int = closedWindowLimit) -> [WindowState] {
        var result = states
        guard let index = result.firstIndex(where: { $0.id == id }) else { return result }
        if result[index].workspaces?.isEmpty ?? true {
            result.remove(at: index)
            return result
        }
        result[index].closedAt = now
        let closed = result.filter { $0.closedAt != nil }.sorted { $0.closedAt! > $1.closedAt! }
        let dropped = Set(closed.dropFirst(limit).map(\.id))
        return result.filter { !dropped.contains($0.id) }
    }

    /// 가장 늦게 닫은 창.
    static func lastClosed(states: [WindowState], claimedIDs: Set<UUID>) -> WindowState? {
        states.filter { $0.closedAt != nil && !claimedIDs.contains($0.id) }
            .max { $0.closedAt! < $1.closedAt! }
    }

    var lastClosedWindowState: WindowState? {
        Self.lastClosed(states: windowStates, claimedIDs: claimedWindowStateIds)
    }

    /// 가장 늦게 닫은 창을 다시 연다. `id`를 주면 그 상태를 새 id로 옮긴다 — 새 창의 scene이 이미 자기 id를
    /// 갖고 있을 때(⌘N) 둘이 어긋나지 않게.
    func claimLastClosedWindowState(as id: UUID? = nil) -> WindowState? {
        guard var state = lastClosedWindowState else { return nil }
        state.closedAt = nil
        if let id, id != state.id {
            windowStates.removeAll { $0.id == state.id }
            state = WindowState(id: id, kind: state.kind, selectedWorkspaceId: state.selectedWorkspaceId,
                                workspaces: state.workspaces, appearance: state.appearance, frame: state.frame,
                                isZoomed: state.isZoomed, isFullscreen: state.isFullscreen)
            windowStates.append(state)
        } else if let index = windowStates.firstIndex(where: { $0.id == state.id }) {
            windowStates[index] = state
        }
        markClaimed(state.id)
        saveWindowStates()
        return state
    }

    func registerClaimed(_ id: UUID) {
        markClaimed(id)
    }

    func containsWindowState(id: UUID) -> Bool {
        windowStates.contains { $0.id == id }
    }

    /// 시작할 때 다시 띄울 창. 사용자가 닫은 창은 들지 않는다.
    func unclaimedWindowStates() -> [WindowState] {
        windowStates.filter {
            !claimedWindowStateIds.contains($0.id)
                && !Self.isDiscardableEmptyWorkspaceState($0)
                && $0.closedAt == nil
        }
    }

    /// An explicitly empty workspace window carries no durable user data. It
    /// should not multiply during macOS scene restoration; a fresh Cmd-N window
    /// remains available while the app is running.
    static func isDiscardableEmptyWorkspaceState(_ state: WindowState) -> Bool {
        state.workspaces?.isEmpty == true
    }

    var claimedCount: Int { claimedWindowStateIds.count }

    func updateWindowState(_ state: WindowState, deferSelectionSave: Bool = false) {
        if let index = windowStates.firstIndex(where: { $0.id == state.id }) {
            windowStates[index] = state
        } else {
            windowStates.append(state)
        }
        if deferSelectionSave { scheduleSelectionSave() } else { saveWindowStates() }
    }

    func removeWindowState(id: UUID) {
        claimedWindowStateIds.remove(id)
        windowStates.removeAll { $0.id == id }
        saveWindowStates()
    }

    private func markClaimed(_ id: UUID) {
        claimedWindowStateIds.insert(id)
    }
}
