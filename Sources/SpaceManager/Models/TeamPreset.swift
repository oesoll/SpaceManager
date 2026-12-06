import Foundation

enum TeamPaneLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case mainLeft = "main-left", mainTop = "main-top", columns, rows, grid

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mainLeft: return "리드 왼쪽 · 작업자 위아래"
        case .mainTop: return "리드 위 · 작업자 나란히"
        case .columns: return "모두 나란히"
        case .rows: return "모두 위아래"
        case .grid: return "격자"
        }
    }
}

struct TeamKind: Codable, Equatable, Sendable {
    struct Role: Codable, Equatable, Sendable {
        var kind: String
        var model: String
        /// Empty for agy: its model ID carries the depth (gemini-4-carbon-high), so orch writes no effort for it.
        var effort: String

        var usesEffort: Bool { kind != "agy" }

        var isComplete: Bool {
            (usesEffort ? [kind, model, effort] : [kind, model])
                .allSatisfy { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
        }
    }

    struct WorkerGroup: Codable, Equatable, Sendable {
        var kind: String
        var model: String
        var effort: String
        var count: Int
        var short: String?

        var role: Role { Role(kind: kind, model: model, effort: effort) }
    }

    let label: String?
    let about: String?
    let lead: Role
    let workers: [WorkerGroup]
    let layout: TeamPaneLayout?
}

// orch's kinds file has no effort for an agy member, and an empty effort is left out when sm writes one back.
extension TeamKind.Role {
    private enum CodingKeys: String, CodingKey { case kind, model, effort }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(String.self, forKey: .kind)
        model = try values.decode(String.self, forKey: .model)
        effort = try values.decodeIfPresent(String.self, forKey: .effort) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(kind, forKey: .kind)
        try values.encode(model, forKey: .model)
        if !effort.isEmpty { try values.encode(effort, forKey: .effort) }
    }
}

extension TeamKind.WorkerGroup {
    private enum CodingKeys: String, CodingKey { case kind, model, effort, count, short }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(String.self, forKey: .kind)
        model = try values.decode(String.self, forKey: .model)
        effort = try values.decodeIfPresent(String.self, forKey: .effort) ?? ""
        count = try values.decode(Int.self, forKey: .count)
        short = try values.decodeIfPresent(String.self, forKey: .short)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(kind, forKey: .kind)
        try values.encode(model, forKey: .model)
        if !effort.isEmpty { try values.encode(effort, forKey: .effort) }
        try values.encode(count, forKey: .count)
        try values.encodeIfPresent(short, forKey: .short)
    }
}

struct TeamPreset: Codable, Equatable, Identifiable, Sendable {
    static let maxWorkers = 64
    enum ID: Codable, Equatable, Hashable, Sendable {
        case catalog(String)
        case favorite(UUID)
    }

    let id: ID
    let title: String
    let about: String?
    var layout: TeamPaneLayout
    var lead: TeamKind.Role
    var workers: [TeamKind.Role]

    var isComplete: Bool { lead.isComplete && workers.allSatisfy(\.isComplete) }

    static func catalog(from data: Data) throws -> [Self] {
        let kinds = try JSONDecoder().decode([String: TeamKind].self, from: data)
        let pinned = ["small", "small-claude", "solo"]
        let keys = pinned.filter { kinds[$0] != nil } + kinds.keys.filter { !pinned.contains($0) }.sorted()
        return try keys.map { key in
            guard let kind = kinds[key], kind.workers.allSatisfy({ (1...maxWorkers).contains($0.count) }),
                  kind.workers.reduce(0, { $0 + $1.count }) <= maxWorkers else {
                throw TeamPresetError("프리셋 \(key)의 작업자 수가 올바르지 않습니다.")
            }
            let workers = kind.workers.flatMap { Array(repeating: $0.role, count: $0.count) }
            return Self(id: .catalog(key), title: kind.label ?? key, about: kind.about,
                        layout: kind.layout ?? .mainLeft, lead: kind.lead, workers: workers)
        }
    }

    func favorite(named title: String) -> Self {
        Self(id: .favorite(UUID()), title: title, about: nil, layout: layout, lead: lead, workers: workers)
    }

    /// A distinct short name per slot prevents orch from reusing a sibling's session.
    var customKind: TeamKind {
        let groups = workers.enumerated().map { index, role in
            TeamKind.WorkerGroup(kind: role.kind, model: role.model, effort: role.effort,
                                 count: 1, short: "w\(index + 1)")
        }
        return TeamKind(label: title, about: about, lead: lead, workers: groups, layout: nil)
    }
}

struct TeamPresetError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
