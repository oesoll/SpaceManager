import SwiftUI

// sm tail already removes control sequences and model reasoning. Group visible rows for touch.
struct ConversationRow: Identifiable {
    enum Role { case user, reply, tools, peer, status }
    let id: String
    let role: Role
    var text: String
    var count: Int

    static func rows(_ text: String, kind: String) -> [Self] {
        var result: [Self] = []
        var repeats: [String: Int] = [:]
        var blank = false
        var code = false
        for line in text.components(separatedBy: "\n") {
            if line.isEmpty { blank = true; continue }
            let role: Role
            var body = line
            let bullet = line.hasPrefix("● ")
            if code {
                role = .reply
            } else if line.hasPrefix("› ") || line.hasPrefix("❯ ") || (kind == "freehand" && line.hasPrefix("> ")) {
                role = .user
                body = String(line.dropFirst(2))
            } else if line.hasPrefix("◆ ") {
                role = line.hasPrefix("◆ service:seol") ? .user : .peer
            } else if line.hasPrefix("⏺ ") || line.hasPrefix("  ⎿") || line.hasPrefix("· ") ||
                        (bullet && (line.contains(" | ") || line.contains(" : ") || line.hasSuffix("(running)"))) {
                role = .tools
            } else if line.hasPrefix("[working") || line.hasPrefix("[blocked") || line.hasPrefix("  ⚠") ||
                        line.hasPrefix("[waiting-on") || line.hasPrefix("[loading conversation") {
                role = .status
            } else if !blank && line.hasPrefix("  ") && (result.last?.role == .peer || result.last?.role == .user) {
                role = result.last?.role ?? .reply
                body = String(line.dropFirst(2))
            } else {
                role = .reply
                if bullet { body = String(line.dropFirst(2)) }
            }
            if body.trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.toggle() }
            if role == .user && body.hasPrefix("[from service:seol"), let end = body.firstIndex(of: "]") {
                body = String(body[body.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            }
            if line.hasPrefix("[peer-id:") { continue }
            let group = role == .tools || (role == .reply && (!blank || code) && !bullet) ||
                ((role == .user || role == .peer) && line.hasPrefix("  "))
            if result.last?.role == role && group {
                let index = result.count - 1
                result[index].text += (blank && role == .reply ? "\n\n" : "\n") + body
                result[index].count += 1
            } else {
                let key = "\(role)-\(body.prefix(72))"
                let number = repeats[key, default: 0]
                repeats[key] = number + 1
                result.append(Self(id: "\(key)-\(number)", role: role, text: body, count: 1))
            }
            blank = false
        }
        return result
    }
}

struct Conversation: View {
    let frame: Frame
    let kind: String
    let fontSize: CGFloat
    let focused: Bool
    let canLoad: Bool
    let older: () -> Void
    let select: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var away = false
    @State private var rows: [ConversationRow] = []
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var preserve: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if canLoad {
                    Button {
                        preserve = rows.first?.id
                        older()
                    } label: {
                        Label("이전 내용", systemImage: "chevron.up")
                            .font(.caption.weight(.medium)).foregroundStyle(Chrome.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                ForEach(rows) { row in
                    ConversationCell(row: row, fontSize: fontSize)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollPosition($position)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentSize.height - g.visibleRect.maxY > 60
        } action: { _, value in away = value }
        .onChange(of: frame.text, initial: true) { _, text in
            let follow = !away || rows.isEmpty
            rows = ConversationRow.rows(text, kind: kind)
            if let target = preserve {
                preserve = nil
                position.scrollTo(id: target, anchor: .top)
            } else if follow {
                position.scrollTo(edge: .bottom)
            }
        }
        .simultaneousGesture(TapGesture().onEnded { if !focused { select() } })
        .overlay(alignment: .bottomTrailing) {
            if away {
                IconButton(title: "최신 내용", image: "arrow.down") {
                    withAnimation(reduce ? nil : .easeOut(duration: 0.18)) { position.scrollTo(edge: .bottom) }
                }
                .background(Chrome.raised, in: Circle()).shadow(color: .black.opacity(0.2), radius: 4)
                .padding(8)
            }
        }
    }
}

private struct ConversationCell: View {
    let row: ConversationRow
    let fontSize: CGFloat
    @State private var expanded = false

    var body: some View {
        Group {
            switch row.role {
            case .user:
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("›").fontWeight(.bold).foregroundStyle(Chrome.accent)
                    Text(verbatim: row.text).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 11).padding(.vertical, 10)
                .background(Chrome.raised, in: .rect(cornerRadius: 11))
            case .peer:
                Text(verbatim: row.text).foregroundStyle(Color(uiColor: .pair(0x9cbcef,0x2f6bd6)))
                    .textSelection(.enabled)
            case .reply:
                MarkdownBody(source: row.text, fontSize: fontSize)
            case .status:
                HStack(spacing: 7) {
                    Activity(state: row.text.hasPrefix("[working") ? "working" : "blocked")
                    Text(verbatim: row.text).font(.footnote).foregroundStyle(Chrome.secondary)
                }
            case .tools:
                VStack(alignment: .leading, spacing: 0) {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "terminal").font(.caption.weight(.medium))
                            Text(row.count == 1 ? "실행" : "실행 \(row.count)").font(.caption.weight(.semibold))
                            Text(verbatim: synopsis).lineLimit(1).truncationMode(.middle)
                                .font(.system(.caption, design: .monospaced)).foregroundStyle(Chrome.tertiary)
                            Spacer(minLength: 0)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2.bold())
                        }
                        .foregroundStyle(Chrome.secondary)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "펼침" : "접힘")
                    if expanded {
                        Text(verbatim: row.text)
                            .font(.system(size: max(12, fontSize - 2), design: .monospaced))
                            .foregroundStyle(Chrome.secondary).lineSpacing(4)
                            .textSelection(.enabled).padding(.bottom, 10)
                    }
                }
                .padding(.horizontal, 10)
                .background(Chrome.sidebar.opacity(0.6), in: .rect(cornerRadius: 10))
            }
        }
        .font(.system(size: fontSize))
        .lineSpacing(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var synopsis: String {
        let last = String(row.text.split(separator: "\n").last ?? "")
        return String(last.drop(while: { " ⏺●·$".contains($0) }).prefix(120))
    }
}

private struct MarkdownBody: View {
    let source: String
    let fontSize: CGFloat

    var body: some View {
        if source.contains("```") {
            Text(verbatim: source).font(.system(size: max(12, fontSize - 1), design: .monospaced))
                .textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Chrome.sidebar, in: .rect(cornerRadius: 9))
        } else {
            Text(formatted)
                .foregroundStyle(Color(uiColor: .pair(0xd0d0d2, 0x2a2a2e))).textSelection(.enabled)
        }
    }

    private var formatted: AttributedString {
        guard source.utf8.count < 16000, var value = try? AttributedString(markdown: source, options:
            .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(source) }
        for run in value.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                value[run.range].font = .system(size: fontSize - 1, design: .monospaced)
                value[run.range].foregroundColor = Color(uiColor: .pair(0x9cbcef, 0x2f6bd6))
            }
            if let link = run.link, link.scheme != "https" && link.scheme != "http" {
                value[run.range].link = nil
            }
        }
        return value
    }
}

struct Composer: View {
    @EnvironmentObject private var screen: Screen
    @FocusState private var typing: Bool
    let pane: String
    let key: String
    let name: String

    private var draft: Binding<String> {
        Binding(get: { screen.drafts[key] ?? "" }, set: { screen.drafts[key] = $0 })
    }

    var body: some View {
        let busy = screen.sending.contains(key)
        let tooLong = draft.wrappedValue.utf8.count > 16384
        let ready = !busy && !tooLong && screen.error == nil &&
            !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 3) {
            if let receipt = screen.receipts[key] {
                Text(receipt).font(.caption).foregroundStyle(Chrome.secondary).padding(.leading, 10)
            }
            if tooLong { Text("내용을 나눠 보내 주세요.").font(.caption).foregroundStyle(Chrome.amber) }
            HStack(alignment: .bottom, spacing: 4) {
                TextField("\(name)에 메시지", text: draft, axis: .vertical)
                    .focused($typing)
                    .lineLimit(1...5).font(.body)
                    .padding(.leading, 13).padding(.vertical, 10)
                    .disabled(busy)
                    .accessibilityLabel("\(name)에 메시지")
                Button {
                    if ready { screen.send(pane) }
                } label: {
                    Group {
                        if busy { ProgressView() }
                        else { Image(systemName: "arrow.up.circle.fill").font(.system(size: 30, weight: .medium)) }
                    }.frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).disabled(!ready)
                .foregroundStyle(ready ? Chrome.accent : Chrome.tertiary).accessibilityLabel("보내기")
            }
            .background(Chrome.raised, in: .rect(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(
                typing ? Chrome.accent.opacity(0.55) : Chrome.tertiary.opacity(0.2), lineWidth: 1))
        }.padding(.horizontal, 9).padding(.vertical, 7)
    }
}
