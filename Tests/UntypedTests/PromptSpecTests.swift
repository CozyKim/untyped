import CryptoKit
import Foundation
import Testing
@testable import Untyped

private func digest(_ messages: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return SHA256.hash(data: try encoder.encode(messages)).map { String(format: "%02x", $0) }.joined()
}

struct PromptSpecTests {
    @Test func defaultPromptMessagesKeepTheirExactBytes() throws {
        // 기본 프롬프트·예시를 일부러 바꿀 때만 갱신한다(로그 실패 패턴 개선: 정정/대조 구분, 용어 6개, 예시 10쌍).
        var config = AppConfig.defaultConfig
        #expect(try digest(RefinementPrompt.messages(for: "원문", prompt: config.dictationPrompt))
            == "f0959b5c28877c5912a230ca10bfda8f1fd1a381e999a792a55e5529c2f687c3")
        #expect(try digest(RefinementPrompt.audioMessages(wav: Data([1, 2, 3]), prompt: config.dictationPrompt))
            == "dc5e5c504692da1ea581344dd78fe3d17e7ba75371a361149fe00bef56efd422")
        config.includeExamples = false
        #expect(try digest(RefinementPrompt.messages(for: "원문", prompt: config.dictationPrompt))
            == "97c3805a04c5fdc64f99f7519a78a233990a18c4a0bf7f749d4e0cdb1fa30df0")
    }

    @Test func customPromptAndExampleSettingAreIndependent() {
        var config = AppConfig.defaultConfig
        config.systemPrompt = "영어로 번역한다."
        #expect(config.dictationPrompt == PromptSpec(system: "영어로 번역한다.", examples: RefinementPrompt.examples))
        config.includeExamples = false
        #expect(config.dictationPrompt == PromptSpec(system: "영어로 번역한다.", examples: []))
    }
}
