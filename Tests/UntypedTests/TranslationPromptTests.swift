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
        #expect(spec.examples.allSatisfy { !TranslationPrompt.isUntranslated($0.output) })
    }

    @Test(arguments: ["회의실을 잡아줘", "PR 리뷰 부탁드려요", "A가나"])
    func mostlyKoreanOutputIsUntranslated(text: String) {
        #expect(TranslationPrompt.isUntranslated(text))
    }

    /// 이름 정도의 한글은 정상 번역이다. 숫자나 이모지뿐이면 옮길 글자가 없다.
    @Test(arguments: ["Please ask 김민수 about it.", "서울駅で会って一緒に行こう。", "AB가나", "3:30", "👍", ""])
    func someHangulOrNoLettersIsAccepted(text: String) {
        #expect(!TranslationPrompt.isUntranslated(text))
    }

    @Test func reasonLabelsNameTheWork() {
        #expect(FallbackReason.timeout.label(for: "번역") == "번역 시간 초과")
        #expect(FallbackReason.failed(detail: "HTTP 500").label(for: "번역") == "번역 서버 오류")
        #expect(FallbackReason.truncated.label(for: "번역") == "최대 토큰 초과")
        #expect(FallbackReason.notTranslated.label(for: "번역") == "번역되지 않음")
        #expect(FallbackReason.timeout.label == "다듬기 시간 초과")
    }
}
