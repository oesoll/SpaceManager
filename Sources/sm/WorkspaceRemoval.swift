import Foundation

struct SidebarEntry { let id: String; let window: String; let name: String; let layout: String; let host: String; let alias: String; let selected: Bool }

/// 사이드바 항목 하나: `--ws` 값(saengjon, flat@arch), 배치 이름, SEOL이 부르는 이름(인체안내서) 무엇으로든.
func findSidebar(_ ref: String, in entries: [SidebarEntry]) -> SidebarEntry? {
    let parts = ref.split(separator: "@", maxSplits: 1).map(String.init)
    if parts.count == 2 { return entries.first { $0.layout == parts[0] && $0.host == layerHost(forAlias: parts[1]) } }
    return entries.first { $0.layout == ref } ?? entries.first { $0.name == ref }
        ?? entries.first { $0.name.lowercased() == ref.lowercased() } ?? entries.first { $0.id.lowercased().hasPrefix(ref.lowercased()) && ref.count >= 4 }
}

func wsRef(_ e: SidebarEntry) -> String { e.host == "mac" ? e.layout : e.layout + "@" + e.host }

struct WorkspaceRemoval {
    let target: String
    let entry: SidebarEntry?
    let layoutRemoved: Bool
    let sessions: [String]
}

private struct OwnerRemoval: Decodable {
    let workspace: String
    let host: String
    let layout_removed: Bool
    let sessions: [String]
}

func performRemoval(_ ref: String, entries: [SidebarEntry]?, sidebarOnly: Bool) throws -> WorkspaceRemoval {
    // Owner callbacks use the canonical layout@host only, never a title, alias or ID prefix.
    let entry = sidebarOnly ? entries?.first { $0.layout + "@" + $0.host == ref }
                            : entries.flatMap { findSidebar(ref, in: $0) }
    if let entry, entry.id.isEmpty || entry.window.isEmpty {
        throw CLIError(message: "사이드바 ID가 없다")
    }
    let target = entry.map(wsRef) ?? ref
    var owner: OwnerRemoval?
    if sidebarOnly {
        guard entry != nil else {
            throw CLIError(message: "사이드바에 \(ref) 워크스페이스가 없다")
        }
    } else {
        let reply = runLayer(["ws", "rm", target, "--no-app", "--json"])
        guard reply.status == 0 else {
            let error = reply.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CLIError(message: error.isEmpty ? "\(target) 삭제 실패 (exit \(reply.status))" : error)
        }
        let expected = target.contains("@") ? target : target + "@mac"
        guard let result = try? JSONDecoder().decode(OwnerRemoval.self, from: reply.out),
              result.workspace + "@" + result.host == expected else {
            throw CLIError(message: "\(target) 삭제 결과를 확인하지 못했다")
        }
        guard result.layout_removed || entry != nil else {
            throw CLIError(message: "\(target) 배치가 없고 사이드바에서도 찾지 못했다")
        }
        owner = result
    }
    if let entry {
        _ = appCall("ws.delete", ["ws": entry.id, "window": entry.window])
    }
    return WorkspaceRemoval(target: target, entry: entry, layoutRemoved: owner?.layout_removed ?? false,
                            sessions: owner?.sessions ?? [])
}
