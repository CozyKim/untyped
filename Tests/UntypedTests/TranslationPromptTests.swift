import Testing
@testable import Untyped

struct TranslationPromptTests {
    @Test(arguments: [
        (TranslationTarget.english, "into English."), (.japanese, "into Japanese."),
        (.simplifiedChinese, "into Simplified Chinese."),
    ])
    func eachTargetNamesItsLanguage(target: TranslationTarget, phrase: String) {
        let spec = TranslationPrompt.spec(for: target)
        #expect(spec.system.contains(phrase))
        #expect(spec.examples.count == 5)
        #expect(spec.examples.allSatisfy { !TranslationPrompt.isUntranslated($0.output, source: $0.input) })
    }

    @Test(arguments: ["회의실을 잡아줘", "PR 리뷰 부탁드려요", "A가나"])
    func mostlyKoreanOutputIsUntranslated(text: String) {
        // 원문보다 훨씬 짧게 줄여 돌려줘도 한국어면 번역이 아니다.
        #expect(TranslationPrompt.isUntranslated(text, source: String(repeating: "가", count: 100)))
    }

    /// 이름 정도의 한글은 정상 번역이다. 숫자나 이모지뿐이면 옮길 글자가 없다.
    @Test(arguments: ["Please ask 김민수 about it.", "서울駅で会って一緒に行こう。", "AB가나", "3:30", "👍", ""])
    func someHangulOrNoLettersIsAccepted(text: String) {
        #expect(!TranslationPrompt.isUntranslated(text, source: "김민수 씨한테 서울역에서 만나자고 해줘"))
    }

    @Test func reasonLabelsNameTheWork() {
        #expect(FallbackReason.timeout.label(for: "번역") == "번역 시간 초과")
        #expect(FallbackReason.failed(detail: "HTTP 500").label(for: "번역") == "번역 서버 오류")
        #expect(FallbackReason.truncated.label(for: "번역") == "최대 토큰 초과")
        #expect(FallbackReason.notTranslated.label(for: "번역") == "번역되지 않음")
        #expect(FallbackReason.timeout.label == "다듬기 시간 초과")
    }
}
