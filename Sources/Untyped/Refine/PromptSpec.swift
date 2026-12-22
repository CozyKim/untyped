import Foundation

/// LLM 요청 앞에 붙는 시스템 프롬프트와 few-shot 예시. 클라이언트에 고정하지 않고 호출마다 넘겨
/// 같은 서버로 용도가 다른 요청을 보낼 수 있게 한다.
struct PromptSpec: Equatable, Sendable {
    struct Example: Equatable, Sendable {
        let input: String
        let output: String
    }

    let system: String
    let examples: [Example]
}
