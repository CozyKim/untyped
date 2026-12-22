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
        // 프롬프트를 호출마다 넘기기 전(f2ba41a)의 코드로 계산한 값이다. 기본 프롬프트를 일부러 바꿀 때만 고친다.
        var config = AppConfig.defaultConfig
        #expect(try digest(RefinementPrompt.messages(for: "원문", prompt: config.dictationPrompt))
            == "e6b773ab3e22eb1b4e9542ae81ed62b62076cef214287d4ec930e50e155056f1")
        #expect(try digest(RefinementPrompt.audioMessages(wav: Data([1, 2, 3]), prompt: config.dictationPrompt))
            == "f26e17b79dd8f9061cd6601b3c2e25cec9808b23f6effa043e696879854412fa")
        config.includeExamples = false
        #expect(try digest(RefinementPrompt.messages(for: "원문", prompt: config.dictationPrompt))
            == "1f08ef45b5afdeb04d9e31534fc0921c1e14380ff853d4b4dcb4d3a8cf9b25d8")
    }

    @Test func customPromptAndExampleSettingAreIndependent() {
        var config = AppConfig.defaultConfig
        config.systemPrompt = "영어로 번역한다."
        #expect(config.dictationPrompt == PromptSpec(system: "영어로 번역한다.", examples: RefinementPrompt.examples))
        config.includeExamples = false
        #expect(config.dictationPrompt == PromptSpec(system: "영어로 번역한다.", examples: []))
    }
}
