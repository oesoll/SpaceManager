import SwiftUI

/// SEOL이 노치나 사이드바에서 에이전트의 질문에 답한다(12/05 SEOL: "seol 시스템에서 질문을 등록하면, sm이나 노치에서
/// 내가 답변 가능한 생태계"). 질문은 에이전트가 `seol-notch`로 올리고, 답은 `peer say --from seol`로 그 에이전트에게
/// 간다. 터미널에 치지 않으니 에이전트가 쓰던 입력과 섞이지 않고, 쉬는 세션은 peer가 깨운다. 에이전트에게는
/// `[from service:seol]` 메시지로 닿는다.
@MainActor
enum AttentionAnswer {
    /// 답을 보낼 곳. seol-notch가 단 주소가 먼저다. 없으면(옛 seol-notch, 훅·터미널 알림) 이 알림이 가리키는 살아 있는
    /// peer 행 — 노치에 뜬 대기 알림이면 거의 다 여기서 찾힌다.
    static func address(for item: AttentionItem, agents: [PeerAgent] = PeerDirectory.shared.agents,
                        localHost: String = PeerDirectory.shared.localHostName) -> String? {
        guard item.state.needsAttention else { return nil }
        if let reply = item.reply, !reply.isEmpty { return reply }
        let matches = agents.filter { !$0.isStale && $0.state != .gone && item.refers(to: $0, localHost: localHost) }
        guard let agent = matches.max(by: { $0.since < $1.since }) else { return nil }
        return agent.name + "@" + agent.host
    }

    /// 에이전트가 받는 글. 답만 보내면 여러 질문을 올린 에이전트가 어느 질문의 답인지 모르므로 질문 앞부분을 붙인다.
    static func body(answer: String, question item: AttentionItem) -> String {
        let question = item.message.split(whereSeparator: \.isNewline).joined(separator: " ")
        let excerpt = question.count > 160 ? String(question.prefix(159)) + "…" : question
        return excerpt.isEmpty ? "SEOL 답: \(answer)" : "SEOL 답: \(answer)\n(질문: \(excerpt))"
    }

    struct Delivery { let address: String; let stage: String }

    /// 보내고, 보낸 질문은 끝남으로 바꾼다. 못 보내면 알림은 그대로 두고 이유를 던진다.
    @discardableResult
    static func send(_ item: AttentionItem, answer raw: String, store: AttentionStore? = nil) async throws -> Delivery {
        let store = store ?? .shared
        let answer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw AttentionError("답이 비어 있어요") }
        guard let address = address(for: item) else {
            throw AttentionError("답을 돌려보낼 에이전트를 찾지 못했어요(세션이 끝났을 수 있어요)")
        }
        let output = try await runPeer(["say", "--from", "seol", address, body(answer: answer, question: item)])
        let reply = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any]
        let stage = reply?["stage"] as? String ?? "sent"
        log(item: item, answer: answer, address: address, stage: stage)
        try store.markAnswered(id: item.id, answer: answer)
        return Delivery(address: address, stage: stage)
    }

    /// peer는 이 맥의 하네스판(~/.smux/bin/peer)이다. PeerDirectory가 목록을 읽는 것과 같은 실행 파일.
    nonisolated static func runPeer(_ arguments: [String]) async throws -> String {
        let executable = ProcessInfo.processInfo.environment["PEER_BIN"] ?? NSHomeDirectory() + "/.smux/bin/peer"
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), output = Pipe(), errors = Pipe()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardOutput = output
                process.standardError = errors
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: timeout)
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    let failure = errors.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timeout.cancel()
                    guard process.terminationStatus == 0 else {
                        let reason = String(decoding: failure + data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        throw AttentionError(reason.isEmpty ? "peer say가 실패했어요" : String(reason.suffix(300)))
                    }
                    continuation.resume(returning: String(decoding: data, as: UTF8.self))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// 무엇을 물었고 뭐라고 답했는지. 노치 알림은 30초 뒤 걷히니, 나중에 찾을 곳은 여기다.
    private static func log(item: AttentionItem, answer: String, address: String, stage: String) {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".space-manager/answers.jsonl")
        let row: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "to": address, "title": item.title,
                                  "question": item.message, "answer": answer, "stage": stage]
        guard var data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}

extension AttentionItem {
    /// 줄에 크게 쓰는 이름: seol-notch는 제목이 "할 일 · 어디"라 뒤가 보낸 칸이고, 훅 알림은 "프로젝트 · 하니스"라 앞이다.
    var sender: String {
        let parts = title.components(separatedBy: " · ")
        if isCall, parts.count > 1 { return parts.dropFirst().joined(separator: " · ") }
        return parts.first ?? title
    }
    /// seol-notch가 적은 SEOL이 할 일("결정", "로그인").
    var action: String? {
        guard isCall else { return nil }
        let first = title.components(separatedBy: " · ").first ?? ""
        return first.isEmpty ? nil : first
    }
}

/// 답 쓰는 칸: 선택지(있으면 한 번 눌러 보냄) + 글 + 보내기 + 그 칸 열기. 노치(검정 바탕)와 사이드바(창의 라이트/다크)가
/// 같은 것을 쓰고 색만 다르다.
struct AnswerComposer: View {
    struct Palette {
        let text: Color, secondary: Color, field: Color, fieldBorder: Color, chip: Color, send: Color, sendText: Color
        static let notch = Palette(text: .white, secondary: .white.opacity(0.5), field: .white.opacity(0.09),
                                   fieldBorder: .white.opacity(0.10), chip: .white.opacity(0.13),
                                   send: .white, sendText: .black)
        static let chrome = Palette(text: Color(Chrome.textPrimary), secondary: Color(Chrome.textTertiary),
                                    field: Color(Chrome.pane), fieldBorder: Color(Chrome.hairline),
                                    chip: Color(Chrome.selection), send: Color(Chrome.accent), sendText: .white)
    }

    static let chipHeight: CGFloat = 26
    static let fieldHeight: CGFloat = 30
    static let spacing: CGFloat = 6
    static func height(choices: [String]?) -> CGFloat {
        ((choices?.isEmpty ?? true) ? 0 : chipHeight + spacing) + fieldHeight + 10
    }

    let choices: [String]
    let sending: Bool
    let palette: Palette
    let send: (String) -> Void
    let open: (() -> Void)?
    @State private var text = ""
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            if !choices.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(choices, id: \.self) { choice in
                            Button { send(choice) } label: {
                                Text(choice)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .frame(height: Self.chipHeight)
                                    .background(Capsule().fill(palette.chip))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(PressScaleStyle())
                            .disabled(sending)
                            .help("\(choice)(으)로 답하기")
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(height: Self.chipHeight)
            }
            HStack(spacing: 6) {
                TextField("", text: $text, prompt: Text(sending ? "보내는 중…" : "답 쓰기").foregroundStyle(palette.secondary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.text)
                    .focused($focused)
                    .onSubmit(submit)
                    .disabled(sending)
                    .padding(.horizontal, 10)
                    .frame(height: Self.fieldHeight)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.field))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.fieldBorder, lineWidth: 1))
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(palette.sendText)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(palette.send.opacity(trimmed.isEmpty || sending ? 0.35 : 1)))
                        .contentShape(Circle())
                }
                .buttonStyle(PressScaleStyle())
                .disabled(trimmed.isEmpty || sending)
                .help("보내기 (↩)")
                .accessibilityLabel("답 보내기")
                if let open {
                    Button(action: open) {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondary)
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .help("이 에이전트 칸 열기")
                    .accessibilityLabel("에이전트 칸 열기")
                }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func submit() {
        guard !trimmed.isEmpty, !sending else { return }
        send(trimmed)
    }
}
