import XCTest
@testable import SpaceManager

/// Local patches: model discovery for newer Claude CLIs, Codex family deduplication, and the agy picker.
final class LocalModelPatchTests: XCTestCase {
    func testClaudeCLIStringTableMatchesSeparatedIdsAndNamesNewestGenerationOnly() {
        let models = ClaudeCLIModelDiscovery.parseStringTable("""
        claude-opus-5-6
        claude-opus-5-5
        claude-opus-5
        claude-opus-4-1
        claude-sonnet-5-6
        claude-sonnet-5-5
        claude-haiku-4-5-20251001
        some text
        Claude Opus 4.1
        Claude Fable 5.2
        Claude Opus 5.5
        Claude Opus 5.6
        Claude Opus 5
        Claude Sonnet 5.5
        Claude Sonnet 5.6
        Claude Haiku 4.5
        """)
        XCTAssertEqual(models.map(\.id), ["claude-opus-5-6", "claude-sonnet-5-6"])
        XCTAssertEqual(models[0].displayName, "Claude Opus 5.6")
    }

    func testClaudeCLIBinaryScanHandlesConcatenatedBunBundleStrings() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("claude-bin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let payload = "xxxclaude-opus-4-8claude-opus-5-5claude-opus-5-6claude-sonnet-5-5claude-sonnet-5-6"
            + "claude-fable-5-1claude-fable-5-2claude-haiku-4-5-20251001claude-haiku-5-5claude-opus-4-20250514yyy"
        try Data(payload.utf8).write(to: tmp)
        let models = ClaudeCLIModelDiscovery.scanBinary(at: tmp)
        XCTAssertEqual(models.map(\.id), ["claude-opus-5-6", "claude-sonnet-5-6", "claude-fable-5-2", "claude-haiku-5-5"])
        XCTAssertEqual(models.map(\.displayName), ["Claude Opus 5.6", "Claude Sonnet 5.6", "Claude Fable 5.2", "Claude Haiku 5.5"])
    }

    func testAdjacentPairsStillWork() {
        let models = ClaudeCLIModelDiscovery.parseStringTable("claude-opus-4-7\nunrelated\nclaude-opus-5\nClaude Opus 5\n")
        XCTAssertEqual(models.map(\.id), ["claude-opus-5"])
    }

    func testCodexModelsKeepNewestGenerationPerFamily() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("codex-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let json = """
        {"models":[
          {"slug":"gpt-6.3-astra","display_name":"GPT-6.3-Astra","visibility":"list","priority":1,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"high"}]},
          {"slug":"gpt-6.2-astra","display_name":"GPT-6.2-Astra","visibility":"list","priority":2},
          {"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","priority":3},
          {"slug":"gpt-reserve","display_name":"GPT-Reserve","visibility":"hide","priority":4},
          {"slug":"gpt-6.1-terra","display_name":"GPT-6.1 Terra","visibility":"list","priority":5},
          {"slug":"gpt-6.1-sol","display_name":"GPT-6.1-Sol","visibility":"list","priority":6},
          {"slug":"gpt-6-astra","display_name":"GPT-6-Astra","visibility":"list","priority":7},
          {"slug":"gpt-6-luna","display_name":"GPT-6-Luna","visibility":"list","priority":9},
          {"slug":"gpt-5.6-luna","display_name":"GPT-5.6-Luna","visibility":"list","priority":12}
        ]}
        """
        try Data(json.utf8).write(to: tmp)
        let models = AgentModelCatalog.codex(cache: tmp)
        XCTAssertEqual(models.map(\.id), ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"])
    }

    func testAgyModelsParseSpaceSeparatedAndSpinnerLines() {
        let models = AgentModelCatalog.parseAgyModels(
            "\r⠋ Fetching available models...\rgemini-4-neon-high            Gemini Neon (High)\n"
            + "gemini-4-neon-xhigh           Gemini Neon (XHigh)\n"
            + "gemini-helium-high            Gemini Helium (High)\n"
            + "gemini-pro-orchestrator-neon  Orchestrator (Neon)\n"
        )
        XCTAssertEqual(models.map(\.name), ["Gemini Neon", "Gemini Helium", "Orchestrator (Neon)"])
        XCTAssertEqual(models[0].efforts, [.high, .xhigh])
        let spec = AgentLaunchSpec(engine: .agy, modelID: models[0].id, effort: .xhigh, name: "gem")
        XCTAssertEqual(Array(SessionLayer.spawnArguments(spec, pane: nil, workingDirectory: "/tmp").suffix(2)),
                       ["--model", "gemini-4-neon-xhigh"])
    }
}
