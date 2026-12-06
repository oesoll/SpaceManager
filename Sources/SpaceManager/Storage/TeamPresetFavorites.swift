import Foundation

/// Separate from orch's catalog and the single-agent picker's defaults.
@MainActor
struct TeamPresetFavorites {
    let file: URL

    init(file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SpaceManager/team-presets.json")) {
        self.file = file
    }

    func load() throws -> [TeamPreset] {
        do {
            return try JSONDecoder().decode([TeamPreset].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func add(_ draft: TeamPreset, named rawName: String) throws -> [TeamPreset] {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, draft.isComplete else {
            throw TeamPresetError("프리셋 이름과 하니스, 모델, effort를 모두 입력하세요.")
        }
        // Re-read before saving: another SM window may have saved since this picker opened.
        var favorites = try load()
        guard !favorites.contains(where: { $0.title.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) else {
            throw TeamPresetError("같은 이름의 즐겨찾기가 있습니다. 다른 이름으로 저장하세요.")
        }
        favorites.append(draft.favorite(named: name))
        try save(favorites)
        return favorites
    }

    func remove(id: TeamPreset.ID) throws -> [TeamPreset] {
        var favorites = try load()
        let before = favorites.count
        favorites.removeAll { $0.id == id }
        guard favorites.count != before else { return favorites }
        try save(favorites)
        return favorites
    }

    private func save(_ favorites: [TeamPreset]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(favorites).write(to: file, options: .atomic)
    }
}
