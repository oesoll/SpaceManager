// 질문 등록 → 노치·사이드바에서 답하기(12/05). 답이 어디로 가는지와 저장 모양을 본다. 실제 peer say는 부르지 않는다.
import Testing
import Foundation
@testable import SpaceManager

@MainActor
struct AttentionAnswerTests {
    func question(reply: String? = "fishing-lead@mac", choices: [String]? = ["A안", "B안"]) -> [String: Any] {
        var args: [String: Any] = ["host": "arch", "source": "sm:fishing-lead", "key": "seol-notch:peer:fishing-lead",
                                   "title": "결정 · fishing-lead", "message": "낚싯대 8자루를 A안으로 갈까요, B안으로 갈까요?",
                                   "state": "waiting"]
        if let reply { args["reply"] = reply }
        if let choices { args["choices"] = choices }
        return args
    }

    func agent(_ name: String, host: String = "arch", state: PeerState = .idle) -> PeerAgent {
        PeerAgent(id: "claude:" + name, name: name, host: host, target: "sm:" + name, state: state, since: Date())
    }

    @Test func aQuestionKeepsWhereItsAnswerGoesAndItsChoices() throws {
        let store = AttentionStore()
        let item = try store.post(question())
        #expect(item.reply == "fishing-lead@mac")
        #expect(item.choices == ["A안", "B안"])
        #expect(item.json["reply"] as? String == "fishing-lead@mac")
        #expect(item.json["choices"] as? [String] == ["A안", "B안"])
        // 다시 읽어도 같다(앱을 다시 켜도 질문이 답할 수 있는 채로 남는다).
        let decoded = try JSONDecoder().decode(AttentionItem.self, from: JSONEncoder().encode(item))
        #expect(decoded == item)
    }

    @Test func oldHistoryWithoutAnswerFieldsStillLoads() throws {
        let legacy = #"{"id":"x","key":"k","host":"mac","source":"","fingerprint":"","title":"t","message":"m","state":"waiting","updatedAt":0}"#
        let item = try JSONDecoder().decode(AttentionItem.self, from: Data(legacy.utf8))
        #expect(item.reply == nil && item.choices == nil)
    }

    @Test func choicesComeAsAListOrOneLineEach() throws {
        #expect(try AttentionStore.choices(["  예 ", "", "아니요"]) == ["예", "아니요"])
        #expect(try AttentionStore.choices("예\n아니요") == ["예", "아니요"])
        #expect(try AttentionStore.choices(nil) == [])
        #expect(throws: AttentionError.self) { try AttentionStore.choices(["1", "2", "3", "4", "5", "6", "7"]) }
        #expect(throws: AttentionError.self) { try AttentionStore.choices([String(repeating: "가", count: 81)]) }
        #expect(throws: AttentionError.self) { try AttentionStore.choices([1, 2]) }
    }

    @Test func aReplyMustBeAPeerAddress() {
        let store = AttentionStore()
        #expect(throws: AttentionError.self) { try store.post(question(reply: "no-host")) }
        #expect(throws: AttentionError.self) { try store.post(question(reply: "a b@mac")) }
        #expect((try? store.post(question(reply: "fine-d2cf1847@mac"))) != nil)
    }

    @Test func theAnswerGoesToTheGivenAddressFirstThenTheSessionTheNoticeIsAbout() throws {
        let store = AttentionStore()
        let explicit = try store.post(question())
        #expect(AttentionAnswer.address(for: explicit, agents: [], localHost: "mac") == "fishing-lead@mac")

        // 옛 seol-notch·훅 알림: 주소가 없으면 그 알림이 가리키는 살아 있는 peer 행.
        let bare = try store.post(question(reply: nil, choices: nil).merging(["key": "other"]) { $1 })
        #expect(AttentionAnswer.address(for: bare, agents: [agent("fishing-lead")], localHost: "mac") == "fishing-lead@arch")
        #expect(AttentionAnswer.address(for: bare, agents: [agent("fishing-lead", state: .gone)], localHost: "mac") == nil)
        #expect(AttentionAnswer.address(for: bare, agents: [agent("someone-else")], localHost: "mac") == nil)
    }

    @Test func anAnsweredQuestionBecomesDoneAndCannotBeAnsweredAgain() throws {
        let store = AttentionStore()
        let item = try store.post(question())
        try store.markAnswered(id: item.id, answer: "A안")
        let done = try #require(store.items.first { $0.id == item.id })
        #expect(done.state == .done)
        #expect(done.message == "답을 보냈어요 · A안")
        #expect(done.choices == nil)
        #expect(AttentionAnswer.address(for: done, agents: [], localHost: "mac") == nil)
        #expect(store.waitingCount == 0)
    }

    @Test func theAgentReadsWhichQuestionTheAnswerIsFor() throws {
        let item = try AttentionStore().post(question())
        let body = AttentionAnswer.body(answer: "B안", question: item)
        #expect(body.hasPrefix("SEOL 답: B안\n(질문: 낚싯대 8자루를"))
        let long = try AttentionStore().post(question().merging(["message": String(repeating: "가", count: 400)]) { $1 })
        #expect(AttentionAnswer.body(answer: "네", question: long).count < 200)
    }
}
