import SwiftUI

struct Selection: Codable, Equatable {
    var workspace: String?
    var tab: String?
    var pane: String?
    var single = false
    var unzoom = false
    var lines = 180
    var revision: String?
    var wantRemote = false
}

struct Space: Decodable, Identifiable {
    let id, name, host, state, appearance: String
    let selected: Bool
    let color: String?
}

struct Notice: Decodable, Identifiable {
    let id, title, message: String
}

struct Detail: Decodable {
    let kind, state: String
    let identity: String?
}

struct Frame: Decodable, Equatable {
    let text: String
    let more: Bool
    let issue: String?
}

struct Snapshot: Decodable {
    let spaces: [Space]
    let notices: [Notice]
    let current, tab, focus, issue: String?
    let layout: WorkspaceLayout?
    let details: [String: Detail]?
    let frames: [String: Frame]?

    var space: Space? { spaces.first { $0.id == current } }
    var active: WorkspaceLayout.Tab? { layout?.tabs.first { $0.id == tab } }

    func name(_ pane: String) -> String {
        if let session = layout?.panes[pane]?.session { return session }
        return "셸 \((active?.root.paneIDs.firstIndex(of: pane) ?? 0) + 1)"
    }

    func priority(_ tab: WorkspaceLayout.Tab) -> String {
        let values = tab.root.paneIDs.compactMap { details?[$0]?.state }
        return ["blocked", "error", "working"].first { values.contains($0) } ?? "idle"
    }
}

struct Update: Decodable {
    let revision: String
    let access: Access?
    let snapshot: Snapshot
}

struct PollID: Equatable {
    let selection: Selection
    let compact: Bool
    let active: Bool
    let generation: Int
}

@MainActor
final class Screen: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var selection = Selection()
    @Published private(set) var generation = 0
    @Published private(set) var client: MacClient? = Connection.saved().map(MacClient.init)
    @Published private(set) var pairing = false
    @Published private(set) var error: String?
    @Published var drafts: [String: String] = [:]
    @Published private(set) var sending: Set<String> = []
    @Published var receipts: [String: String] = [:]
    @Published var invite: Connection?
    @Published var pending: Connection?

    func send(_ pane: String) {
        guard let client, let snap = snapshot, let workspace = snap.current, let tab = snap.tab,
              let key = snap.details?[pane]?.identity, let text = drafts[key],
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 16384, !sending.contains(key), error == nil else { return }
        let operation = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let message = Outgoing(workspace: workspace, tab: tab, pane: pane, identity: key,
                               operation: operation, text: text)
        sending.insert(key)
        receipts[key] = nil
        Task {
            let result = (try? await client.submit(message)) ?? "uncertain"
            sending.remove(key)
            guard client === self.client else { return }
            switch result {
            case "delivered", "accepted", "queued", "held":
                if drafts[key] == text { drafts[key] = nil }
                receipts[key] = result == "delivered" ? "전송됨" : result == "accepted" ? "접수됨" : "전달 대기 중"
                retry()
                if result == "delivered" || result == "accepted" {
                    try? await Task.sleep(for: .seconds(3))
                    if receipts[key] == "전송됨" || receipts[key] == "접수됨" {
                        receipts[key] = nil
                    }
                }
            case "rejected", "failed":
                receipts[key] = "전송하지 못했어요. 대화와 작업 상태를 확인해 주세요."
                retry()
            default:
                receipts[key] = "수신 여부를 확인할 수 없어요. 대화를 확인해 주세요."
            }
        }
    }

    func receive(_ url: URL) {
        guard !pairing else { return }
        do {
            let next = try Connection(invitation: url)
            if client == nil { connect(next) } else { invite = next }
        } catch { self.error = error.localizedDescription }
    }

    func connect(_ code: Connection) {
        guard !pairing else { return }
        invite = nil
        pairing = true
        pending = code
        error = nil
        Task {
            defer { pairing = false }
            do {
                let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
                let paired = try await MacClient(code).pair(device: device)
                try paired.save()
                pending = nil
                snapshot = nil
                selection = Selection()
                client = MacClient(paired)
                retry()
            } catch {
                self.error = (error as? MobileError ?? .offline).localizedDescription
            }
        }
    }

    func forget() {
        Connection.forget()
        drafts.removeAll()
        receipts.removeAll()
        client = nil
        snapshot = nil
        pending = nil
        selection = Selection()
        retry()
    }

    func retry() {
        error = nil
        generation += 1
    }

    func choose(space: String?) {
        selection = Selection(workspace: space)
    }

    func choose(tab: String) {
        selection = Selection(workspace: snapshot?.current, tab: tab)
    }

    func choose(pane: String, zoom: Bool = false, unzoom: Bool = false) {
        selection = Selection(workspace: snapshot?.current, tab: snapshot?.tab, pane: pane,
                              single: zoom, unzoom: unzoom)
    }

    func older(_ pane: String) {
        selection = Selection(workspace: snapshot?.current, tab: snapshot?.tab, pane: pane,
                              single: selection.single, unzoom: selection.unzoom,
                              lines: selection.lines < 540 ? 540 : 1500)
    }

    func poll(_ id: PollID) async {
        guard let client, id.active else { return }
        var query = id.selection
        query.single = query.single || id.compact
        query.wantRemote = client.connection.access == nil
        var failures = 0
        while !Task.isCancelled {
            do {
                let update = try await client.fetch(query)
                guard !Task.isCancelled, client === self.client, id.selection == selection else { return }
                if let update {
                    query.revision = update.revision
                    snapshot = update.snapshot
                    if let access = update.access, client.connection.access == nil {
                        var connection = client.connection
                        connection.access = access
                        try connection.save()
                        self.client = MacClient(connection)
                        retry()
                        return
                    }
                }
                if error != nil { error = nil }
                failures = 0
            } catch {
                guard !Task.isCancelled, client === self.client, id.selection == selection else { return }
                let why = error as? MobileError ?? .offline
                if why == .denied {
                    forget()
                    self.error = why.localizedDescription
                    return
                }
                self.error = why.localizedDescription
                failures += 1
            }
            let delay = failures == 0 ? 1.2 : min(12, Double(failures) * 2)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }
}
