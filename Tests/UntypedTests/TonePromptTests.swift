import Testing
@testable import Untyped

struct TonePromptTests {
    @Test(arguments: [(Tone.formal, "합니다체"), (.casual, "해요체")])
    func onlyTheLastRuleChanges(tone: Tone, ending: String) {
        let lines = TonePrompt.spec(for: tone, customSystemPrompt: nil, includeExamples: true).system.split(separator: "\n")
        let original = RefinementPrompt.defaultSystemPrompt.split(separator: "\n")
        #expect(lines.count == original.count)
        let changed = zip(lines, original).filter { $0 != $1 }.map(\.0)
        #expect(changed.count == 1)
        #expect(changed.first?.hasPrefix("4. ") == true)
        #expect(changed.first?.contains(ending) == true)
    }

    @Test(arguments: [(Tone.formal, "회의실을 3층으로 잡아 주십시오"), (.casual, "회의실을 3층으로 잡아 주세요")])
    func examplesReuseTheDictationInputsAndKeepLists(tone: Tone, output: String) {
        let examples = TonePrompt.spec(for: tone, customSystemPrompt: nil, includeExamples: true).examples
        #expect(examples.count == 14)
        #expect(examples.prefix(10).map(\.input) == RefinementPrompt.examples.map(\.input))
        #expect(examples.contains(.init(input: "그 뭐지 그 회의실을 음 3층으로 잡아줘", output: output)))
        #expect(examples.contains(.init(input: "견적서 계약서 세금계산서", output: "견적서, 계약서, 세금계산서")))
    }

    /// 짧은 명령·요청 예시가 없으면 편하게에서 "진행할게요"처럼 말하는 주체가 바뀐다.
    @Test(arguments: [(Tone.formal, "일단 먼저 진행해 주십시오"), (.casual, "일단 먼저 진행해 주세요")])
    func examplesKeepImperativeSpeakerDirection(tone: Tone, output: String) {
        let examples = TonePrompt.spec(for: tone, customSystemPrompt: nil, includeExamples: true).examples
        #expect(examples.contains(.init(input: "일단 먼저 진행해", output: output)))
    }

    /// 반말을 높이는 예시만 있으면 편하게에서 "-겠습니다"와 "부탁드립니다"가 그대로 남는다.
    @Test(arguments: [(Tone.formal, "자료 검토 부탁드립니다, 끝나면 제가 정리하겠습니다"), (.casual, "자료 검토 부탁드려요, 끝나면 제가 정리할게요")])
    func examplesShowFormalSpeechInEachTone(tone: Tone, output: String) {
        let examples = TonePrompt.spec(for: tone, customSystemPrompt: nil, includeExamples: true).examples
        #expect(examples.contains(.init(input: "자료 검토 부탁드립니다 끝나면 제가 정리하겠습니다", output: output)))
    }

    @Test func customPromptGetsOneLineAndTonedExamples() {
        let custom = TonePrompt.spec(for: .casual, customSystemPrompt: "내 규칙", includeExamples: true)
        #expect(custom.system == "내 규칙\n문장 끝은 해요체('-어요', '-예요', '-세요')로 맞춘다. 뜻과 말하는 주체(요청·명령·질문·서술)는 바꾸지 않는다.")
        #expect(custom.examples == TonePrompt.spec(for: .casual, customSystemPrompt: nil, includeExamples: true).examples)
    }

    @Test func examplesFollowTheSetting() {
        #expect(TonePrompt.spec(for: .formal, customSystemPrompt: "내 규칙", includeExamples: false).examples.isEmpty)
    }
}
