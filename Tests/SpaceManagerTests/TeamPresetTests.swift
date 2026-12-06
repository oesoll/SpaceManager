import XCTest
@testable import SpaceManager

final class TeamPresetTests: XCTestCase {
    private static let kinds = Data("""
    {
      "solo": {"label":"Lead only","lead":{"kind":"claude","model":"opus","effort":"xhigh"},"workers":[]},
      "small": {"label":"Small team","lead":{"kind":"claude","model":"opus","effort":"xhigh"},
         "workers":[{"kind":"codex","model":"gpt-6.2-sol","effort":"high","count":2,"short":"sol"}]}
    }
    """.utf8)

    func testCatalogUsesOrchRolesAndExpandsWorkerGroupsIntoEditableSlots() throws {
        let presets = try TeamPreset.catalog(from: Self.kinds)
        let small = try XCTUnwrap(presets.first)
        XCTAssertEqual(small.id, .catalog("small"))
        XCTAssertEqual(small.layout, .mainLeft)
        XCTAssertEqual(small.lead, .init(kind: "claude", model: "opus", effort: "xhigh"))
        XCTAssertEqual(small.workers.map(\.model), ["gpt-6.2-sol", "gpt-6.2-sol"])
        XCTAssertEqual(presets.last?.workers, [])
    }

    func testAgyMemberHasNoEffortAndRoundTripsWithoutOne() throws {
        // orch's small-agy kind: agy's model ID carries the depth, so the spec has no effort.
        let data = Data("""
        {"small-agy": {"lead":{"kind":"claude","model":"opus","effort":"xhigh"},
          "workers":[{"kind":"agy","model":"gemini-4-carbon-high","count":1,"short":"agy"}]}}
        """.utf8)
        let preset = try XCTUnwrap(TeamPreset.catalog(from: data).first)
        let agy = try XCTUnwrap(preset.workers.first)
        XCTAssertEqual(agy, .init(kind: "agy", model: "gemini-4-carbon-high", effort: ""))
        XCTAssertTrue(preset.isComplete)
        XCTAssertFalse(TeamKind.Role(kind: "claude", model: "opus", effort: "").isComplete)

        let written = try JSONEncoder().encode(preset.customKind)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let worker = try XCTUnwrap((object["workers"] as? [[String: Any]])?.first)
        XCTAssertNil(worker["effort"])
        XCTAssertEqual((object["lead"] as? [String: Any])?["effort"] as? String, "xhigh")
        XCTAssertEqual(try JSONDecoder().decode(TeamKind.self, from: written).workers.map(\.role), preset.workers)
    }

    @MainActor
    func testFavoritesRoundTripIndividualOverridesWithoutOverwritingAnotherWindow() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("team-presets.json")
        let store = TeamPresetFavorites(file: file)
        let otherWindow = TeamPresetFavorites(file: file)
        XCTAssertEqual(try store.load(), [])
        var draft = try XCTUnwrap(TeamPreset.catalog(from: Self.kinds).first)
        draft.layout = .rows
        draft.workers[1] = .init(kind: "claude", model: "sonnet", effort: "medium")
        let first = try XCTUnwrap(store.add(draft, named: "Mixed").first)
        draft.layout = .columns
        draft.workers.removeFirst()
        let second = try XCTUnwrap(otherWindow.add(draft, named: "Columns").last)
        XCTAssertThrowsError(try otherWindow.add(draft, named: " mixed "))
        let saved = try TeamPresetFavorites(file: file).load()
        XCTAssertEqual(saved, [first, second])
        guard case .favorite = first.id else { return XCTFail("Favorite reused a catalog ID") }
        XCTAssertEqual(first.layout, .rows)
        XCTAssertEqual(first.workers.map(\.model), ["gpt-6.2-sol", "sonnet"])
        XCTAssertEqual(second.workers.map(\.model), ["sonnet"])
    }

    func testLaunchScopesWorkspaceTabAndLayoutAndRemovesCustomKindsAfterProcess() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("orch")
        let capture = folder.appendingPathComponent("captured.json")
        let customPath = folder.appendingPathComponent("custom-path")
        // A fake executable verifies the process boundary without launching any real sessions.
        try """
        #!/bin/sh
        [ "$1/$2/$3" = 'team/new/Team with spaces' ] || exit 21
        [ "$4/$5/$6/$7" = '--ws/demo@arch/--tab/tab-stable' ] || exit 22
        [ "$8/$9/${10}/${11}" = "--kind/$EXPECTED_KIND/--layout/rows" ] || exit 23
        [ . -ef "$EXPECTED_CWD" ] || { printf 'cwd: %s, expected: %s\\n' "$PWD" "$EXPECTED_CWD" >&2; exit 24; }
        if [ "$EXPECTED_KIND" = sm-custom ]; then
          printf '%s' "$ORCH_KINDS" > "$CAPTURE_PATH"
          /bin/cp "$ORCH_KINDS" "$CAPTURE_JSON" || exit 25
        else
          [ "$ORCH_KINDS" = "$SHARED_CATALOG" ] || exit 26
        fi
        echo 'non-JSON log on stderr' >&2
        if [ "$EXPECTED_KIND" = sm-custom ]; then
          printf '%s\\n' '{"tab":null,"tab_id":"tab-stable","started":["lead","worker-1"],"attached":[],"errors":[{"error":"tab no longer blank"}]}'
        else
          printf '%s\\n' '{"tab":"tab-stable","tab_id":"tab-stable","started":["lead","worker-1","worker-2"],"attached":["lead","worker-1","worker-2"],"errors":[]}'
        fi
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let shared = folder.appendingPathComponent("shared.json")
        try Self.kinds.write(to: shared)
        let original = try XCTUnwrap(TeamPreset.catalog(from: Self.kinds).first)
        var draft = original
        draft.layout = .rows

        for edited in [false, true] {
            if edited { draft.workers[1] = .init(kind: "claude", model: "sonnet", effort: "medium") }
            let command = TeamPresetCommand(executable: executable, environment: [
                "EXPECTED_CWD": folder.path,
                "EXPECTED_KIND": edited ? "sm-custom" : "small",
                "ORCH_KINDS": shared.path, "SHARED_CATALOG": shared.path,
                "CAPTURE_JSON": capture.path, "CAPTURE_PATH": customPath.path
            ])
            let result = try await command.launch(name: "Team with spaces",
                destination: .init(ws: "demo@arch", tabID: "tab-stable", workingDirectory: folder),
                draft: draft, original: original)
            XCTAssertEqual(result.tabID, "tab-stable")
            XCTAssertTrue(result.didStartTeam)
            if edited {
                XCTAssertNil(result.tab)
                XCTAssertEqual(result.detachedSessions, ["lead", "worker-1"])
                XCTAssertEqual(result.errors.first?.error, "tab no longer blank")
                XCTAssertFalse(result.confirmsFill(of: "tab-stable", memberCount: 3))
            } else {
                XCTAssertTrue(result.confirmsFill(of: "tab-stable", memberCount: 3))
                XCTAssertFalse(result.confirmsFill(of: "other-tab", memberCount: 3))
                XCTAssertTrue(result.detachedSessions.isEmpty)
            }
        }
        let kinds = try JSONDecoder().decode([String: TeamKind].self, from: Data(contentsOf: capture))
        let custom = try XCTUnwrap(kinds["sm-custom"])
        XCTAssertEqual(custom.workers.map(\.role), draft.workers)
        XCTAssertEqual(custom.workers.map(\.count), [1, 1])
        XCTAssertEqual(Set(custom.workers.compactMap(\.short)).count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try String(contentsOf: customPath, encoding: .utf8)))
        XCTAssertEqual(try Data(contentsOf: shared), Self.kinds)
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}
