import Foundation

enum AgentEffort: String, CaseIterable, Identifiable, Codable, Sendable {
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .low: return "낮음"
        case .medium: return "중간"
        case .high: return "높음"
        case .xhigh: return "매우 높음"
        case .max: return "최대"
        case .ultra: return "울트라"
        }
    }
}

struct ClaudeModelOption: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let supportedEfforts: [AgentEffort]

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case supportedEfforts = "supported_efforts"
    }

    init(
        id: String,
        displayName: String,
        supportedEfforts: [AgentEffort] = [.low, .medium, .high, .xhigh, .max]
    ) {
        self.id = id
        self.displayName = displayName
        self.supportedEfforts = supportedEfforts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        supportedEfforts = try container.decodeIfPresent(
            [AgentEffort].self,
            forKey: .supportedEfforts
        ) ?? [.low, .medium, .high, .xhigh, .max]
    }
}

enum ClaudeCLIModelDiscovery {
    private static let lock = NSLock()
    private static var cached: (path: String, stringsPath: String, signature: FileSignature, models: [ClaudeModelOption])?

    private static let familyOrder = ["opus", "sonnet", "fable", "haiku"]
    private static let families: Set<String> = Set(familyOrder)

    static func discover(executablePath: String? = nil, stringsPath: String = "/usr/bin/strings") -> [ClaudeModelOption] {
        let candidate = executablePath ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/claude").path
        let executable = URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
        // Every picker shares discovery; a CLI upgrade invalidates it.
        return lock.withLock {
            guard let signature = FileSignature.read(executable) else { return [] }
            if let cached, cached.path == executable.path, cached.stringsPath == stringsPath,
               cached.signature == signature { return cached.models }
            // Newer Claude CLIs (Bun .app bundles) concatenate string literals without \0 or \n, so
            // scanning raw bytes directly finds all model IDs reliably and avoids spawning `strings`.
            let models = scanBinary(at: executable)
            if !models.isEmpty {
                cached = (executable.path, stringsPath, signature, models)
                return models
            }
            return []
        }
    }

    /// Scan arbitrary bytes (including concatenated Bun JS bundles) for `claude-<family>-<major>[-<minor>]`
    /// IDs (excluding dated variants like `-20250514`), keeping only each family's newest `(major, minor)`.
    static func scanBinary(at url: URL) -> [ClaudeModelOption] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let chunkSize = 1 << 20  // 1 MB chunks
        let overlap = 64
        var tail = Data()
        var found: [String: (major: Int, minor: Int, id: String)] = [:]
        while let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty {
            var buf = tail
            buf.append(chunk)
            collectModelIDs(from: buf, into: &found)
            tail = buf.count > overlap ? Data(buf.suffix(overlap)) : buf
        }
        return orderedOptions(from: found)
    }

    static func parseStringTable(_ output: String) -> [ClaudeModelOption] {
        // First preserve adjacent pair matching for explicit test/legacy tables, then merge separated
        // ID + display matches and raw embedded IDs, keeping each family's newest (major, minor).
        var parser = StringTableParser()
        parser.consume(Data(output.utf8))
        parser.finish()
        let parsed = parser.result()
        if !parsed.isEmpty { return parsed }
        var found: [String: (major: Int, minor: Int, id: String)] = [:]
        collectModelIDs(from: Data(output.utf8), into: &found)
        return orderedOptions(from: found)
    }

    private static func collectModelIDs(from data: Data, into found: inout [String: (major: Int, minor: Int, id: String)]) {
        // Search for ASCII "claude-" (0x63 0x6c 0x61 0x75 0x64 0x65 0x2d)
        let needle: [UInt8] = [0x63, 0x6c, 0x61, 0x75, 0x64, 0x65, 0x2d]
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            var i = 0
            while i + 10 < count {
                if base[i] == needle[0] && base[i + 1] == needle[1] && base[i + 2] == needle[2]
                    && base[i + 3] == needle[3] && base[i + 4] == needle[4]
                    && base[i + 5] == needle[5] && base[i + 6] == needle[6] {
                    // Bun concatenates string literals directly (e.g. "claude-sonnet-4-5claude-opus-5-6"),
                    // so only skip provider-prefixed IDs like "anthropic.claude-..." or "vertex/claude-...".
                    let prevOK = (i == 0) || (base[i - 1] != 0x2e && base[i - 1] != 0x2f) // not '.' or '/'
                    if prevOK {
                        var j = i + 7
                        // Read family letters [a-z]
                        let famStart = j
                        while j < count && base[j] >= 0x61 && base[j] <= 0x7a { j += 1 }
                        let famLen = j - famStart
                        if famLen >= 4 && famLen <= 6 && j < count && base[j] == 0x2d {
                            let fam = String(decoding: UnsafeBufferPointer(start: base + famStart, count: famLen), as: UTF8.self)
                            if families.contains(fam) {
                                j += 1 // skip '-'
                                // Parse major digits (1-2 digits)
                                let majStart = j
                                while j < count && base[j] >= 0x30 && base[j] <= 0x39 { j += 1 }
                                let majLen = j - majStart
                                if majLen >= 1 && majLen <= 2,
                                   let major = Int(String(decoding: UnsafeBufferPointer(start: base + majStart, count: majLen), as: UTF8.self)) {
                                    var minor = 0
                                    var hasMinor = false
                                    var isDated = false
                                    if j < count && base[j] == 0x2d {
                                        let nextStart = j + 1
                                        var k = nextStart
                                        while k < count && base[k] >= 0x30 && base[k] <= 0x39 { k += 1 }
                                        let nextLen = k - nextStart
                                        if nextLen >= 1 && nextLen <= 2,
                                           let mVal = Int(String(decoding: UnsafeBufferPointer(start: base + nextStart, count: nextLen), as: UTF8.self)) {
                                            minor = mVal
                                            hasMinor = true
                                            j = k
                                            // Check if followed by a dated suffix like -20250514
                                            if j + 9 <= count && base[j] == 0x2d {
                                                var d = j + 1
                                                while d < count && base[d] >= 0x30 && base[d] <= 0x39 { d += 1 }
                                                if d - (j + 1) >= 8 { isDated = true }
                                            }
                                        } else if nextLen >= 8 {
                                            isDated = true
                                        }
                                    }
                                    // Skip dated variants and non-standard suffixes like @20250514
                                    let afterBad = (j < count && base[j] == 0x40) // '@'
                                    if !isDated && !afterBad {
                                        let id = hasMinor ? "claude-\(fam)-\(major)-\(minor)" : "claude-\(fam)-\(major)"
                                        let prev = found[fam]
                                        if prev == nil || (major, minor) > (prev!.major, prev!.minor) {
                                            found[fam] = (major, minor, id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    i += 7
                } else {
                    i += 1
                }
            }
        }
    }

    private static func isWordChar(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7a) || (b >= 0x41 && b <= 0x5a) || (b >= 0x30 && b <= 0x39) || b == 0x2d || b == 0x5f
    }

    private static func orderedOptions(from found: [String: (major: Int, minor: Int, id: String)]) -> [ClaudeModelOption] {
        familyOrder.compactMap { fam in
            guard let item = found[fam] else { return nil }
            let version = item.id.split(separator: "-").dropFirst(2).joined(separator: ".")
            let display = "Claude \(fam.capitalized) \(version)"
            return ClaudeModelOption(id: item.id, displayName: display)
        }
    }

    /// Retain only the adjacent candidate lines, not the CLI's entire string table.
    private struct StringTableParser {
        private var partial = Data()
        private var skipping = false
        private var previous: String?
        private var seen = Set<String>()
        private(set) var models: [ClaudeModelOption] = []
        private var ids = Set<String>()
        private var displays: [String] = []

        /// Adjacent pairs first, in table order; then display names whose id the table also holds, keeping
        /// only each family's newest `(major, minor)` so legacy entries stay out.
        func result() -> [ClaudeModelOption] {
            var out = models
            var seen = self.seen
            let loose: [(model: ClaudeModelOption, family: String, major: Int, minor: Int)] = displays.compactMap { display in
                guard let id = ClaudeCLIModelDiscovery.id(forDisplay: display), ids.contains(id) else { return nil }
                let pieces = id.split(separator: "-").map(String.init)
                guard let major = Int(pieces[2]) else { return nil }
                let minor = pieces.count > 3 ? (Int(pieces[3]) ?? 0) : 0
                return (ClaudeModelOption(id: id, displayName: display), pieces[1], major, minor)
            }
            var newest: [String: (Int, Int)] = [:]
            for entry in loose {
                let ver = (entry.major, entry.minor)
                if let cur = newest[entry.family] {
                    if ver > cur { newest[entry.family] = ver }
                } else {
                    newest[entry.family] = ver
                }
            }
            for entry in loose where newest[entry.family].map({ $0 == (entry.major, entry.minor) }) == true
                && seen.insert(entry.model.id).inserted {
                out.append(entry.model)
            }
            return out
        }

        mutating func consume(_ data: Data) {
            var start = data.startIndex
            while start < data.endIndex {
                let end = data[start...].firstIndex(of: 10) ?? data.endIndex
                if !skipping {
                    if partial.count + end - start <= 4096 { partial.append(data[start..<end]) }
                    else { partial.removeAll(keepingCapacity: true); skipping = true; previous = nil }
                }
                if end < data.endIndex { finish(); start = end + 1 }
                else { break }
            }
        }

        mutating func finish() {
            if !skipping, let raw = String(data: partial, encoding: .utf8), !raw.isEmpty {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if let previous, let model = parsePair(idLine: previous, displayLine: line), seen.insert(model.id).inserted {
                    models.append(model)
                }
                if line.hasPrefix("claude-"), ClaudeCLIModelDiscovery.isModelID(line) {
                    ids.insert(line)
                } else if line.hasPrefix("Claude "), ClaudeCLIModelDiscovery.id(forDisplay: line) != nil,
                          !displays.contains(line) {
                    displays.append(line)
                }
                previous = line
            }
            partial.removeAll(keepingCapacity: true)
            skipping = false
        }
    }

    /// claude-<family>-<n>[-<n>…], digits only after the family (no dated or suffixed variants).
    fileprivate static func isModelID(_ line: String) -> Bool {
        let pieces = line.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        return pieces.count >= 3 && pieces[0] == "claude" && families.contains(pieces[1])
            && pieces.dropFirst(2).allSatisfy { Int($0) != nil }
    }

    /// "Claude Opus 5.6" → "claude-opus-5-6".
    fileprivate static func id(forDisplay line: String) -> String? {
        let words = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard words.count == 3, words[0] == "Claude", words[1] == words[1].capitalized,
              families.contains(words[1].lowercased()) else { return nil }
        let version = words[2].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !version.isEmpty, version.allSatisfy({ Int($0) != nil }) else { return nil }
        return "claude-" + words[1].lowercased() + "-" + version.joined(separator: "-")
    }

    private static func parsePair(idLine: String, displayLine: String) -> ClaudeModelOption? {
        let pieces = idLine.split(separator: "-").map(String.init)
        guard pieces.count >= 3,
              pieces[0] == "claude",
              families.contains(pieces[1]),
              pieces.dropFirst(2).allSatisfy({ Int($0) != nil }) else { return nil }
        let expectedDisplay = "Claude \(pieces[1].capitalized) "
            + pieces.dropFirst(2).joined(separator: ".")
        guard displayLine == expectedDisplay else { return nil }
        return ClaudeModelOption(id: idLine, displayName: displayLine)
    }
}
