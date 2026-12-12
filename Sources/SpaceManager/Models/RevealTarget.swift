import Foundation

/// A session's host can differ from the host of the layout displaying it.
struct RevealTarget {
    let name: String
    let host: String

    struct Placement: Equatable {
        let workspace: String
        let host: String
        let pane: String?

        var key: String { LayoutDirectory.key(workspace: workspace, host: host) }
    }

    func attachment(on layoutHost: String) -> String {
        host == layoutHost ? name : name + "@" + host
    }

    /// Only panes reachable from a tab can be revealed. IDs can be reused between snapshots.
    func pane(in layout: WorkspaceLayout, hint: String? = nil) -> String? {
        func matches(_ id: String) -> Bool {
            guard let agent = layout.agent(inPane: id) else { return false }
            return agent.host == host && agent.name.caseInsensitiveCompare(name) == .orderedSame
        }
        if let hint, matches(hint), layout.tab(containing: hint) != nil { return hint }
        for tab in layout.tabs {
            if let id = tab.root.paneIDs.first(where: matches) { return id }
        }
        return nil
    }

    enum Route: Equatable {
        case sm(Placement?)
        case fine(parent: String, fallback: Placement?)
    }

    func route(ownerWorkspace: String?, ownerPane: String?, layouts: [String: WorkspaceLayout],
               fineTab: String?) -> Route {
        let place = placement(ownerWorkspace: ownerWorkspace, ownerPane: ownerPane, layouts: layouts)
        if let fineTab, place?.pane == nil { return .fine(parent: fineTab, fallback: place) }
        return .sm(place)
    }

    /// A remote owner may have no snapshot until its workspace is selected.
    /// A workspace alone in 'where' is only a guess based on origin or cwd.
    private func placement(ownerWorkspace: String?, ownerPane: String?,
                           layouts: [String: WorkspaceLayout]) -> Placement? {
        let owner = ownerWorkspace.map { Placement(workspace: $0, host: host, pane: nil) }
        if let owner {
            if let layout = layouts[owner.key] {
                if let id = pane(in: layout, hint: ownerPane) {
                    return Placement(workspace: owner.workspace, host: host, pane: id)
                }
            } else if let ownerPane {
                return Placement(workspace: owner.workspace, host: host, pane: ownerPane)
            }
        }
        for (key, layout) in layouts where key != owner?.key {
            if let id = pane(in: layout) {
                return Placement(workspace: layout.workspace, host: layout.host, pane: id)
            }
        }
        return owner
    }
}
