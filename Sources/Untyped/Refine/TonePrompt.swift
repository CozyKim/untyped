import Foundation

/// 받아쓰기의 말투. 지정하지 않은 앱은 `Tone?`의 nil이다. rawValue가 설정 파일의 값이다.
enum Tone: String, Codable, CaseIterable, Sendable {
    case formal, casual

    var displayName: String {
        switch self {
        case .formal: "정중하게"
        case .casual: "편하게"
        }
    }

    /// 프롬프트에 적는 문체 이름과 어미.
    fileprivate var ending: String {
        switch self {
        case .formal: "합니다체('-습니다', '-습니까', '-십시오')"
        case .casual: "해요체('-어요', '-예요', '-세요')"
        }
    }
}

enum TonePrompt {
    /// 기본 프롬프트에는 규칙을 더하지 않고 마지막 규칙을 바꾼다. 규칙이 늘면 각각의 영향력이 희석되고, 원래의
    /// "그 외의 내용은 바꾸지 않는다"가 말투 변경과 부딪친다. 직접 고친 프롬프트에는 바꿀 규칙이 없으므로 한 줄을
    /// 붙인다.
    static func spec(for tone: Tone, customSystemPrompt: String?, includeExamples: Bool) -> PromptSpec {
        let system = if let customSystemPrompt {
            customSystemPrompt + "\n문장 끝은 \(tone.ending)로 맞춘다. 뜻과 내용은 바꾸지 않는다."
        } else {
            RefinementPrompt.systemPrompt(
                lastRule: "문장부호와 띄어쓰기를 정리하고, 문장 끝을 \(tone.ending)로 맞춘다. 그 외의 내용은 바꾸지 않는다."
            )
        }
        return PromptSpec(system: system, examples: includeExamples ? examples(for: tone) : [])
    }

    /// 직접 고친 프롬프트에도 말투에 맞춘 예시를 쓴다. 지시 한 줄만 붙이고 기존 예시를 두면 예시의 말투를 따라가
    /// 지시가 거의 듣지 않는다. 바꿀 때는 Scripts/evaluate-prompts.sh tone으로 확인한다.
    private static func examples(for tone: Tone) -> [PromptSpec.Example] {
        let shared = zip(RefinementPrompt.examples, outputs).map { example, output in
            (input: example.input, formal: output.formal, casual: output.casual)
        }
        return (shared + extraExamples).map { example in
            let output = switch tone {
            case .formal: example.formal
            case .casual: example.casual
            }
            return .init(input: example.input, output: output)
        }
    }

    /// `RefinementPrompt.examples`와 같은 순서의 결과 문장.
    private static let outputs: [(formal: String, casual: String)] = [
        ("오늘 저녁에 자료를 보내드리겠습니다", "오늘 저녁에 자료를 보내드릴게요"),
        ("회의실을 3층으로 잡아 주십시오", "회의실을 3층으로 잡아 주세요"),
        ("보고서는 김 대리가 쓰고 발표도 김 대리가 합니다", "보고서는 김 대리가 쓰고 발표도 김 대리가 해요"),
        ("deploy는 staging에 먼저 하고 production은 그 다음에 하고 log도 확인해 주십시오",
         "deploy는 staging에 먼저 하고 production은 그 다음에 하고 log도 확인해 주세요"),
        ("이번 분기 목표는 신규 사용자 확보하고 이탈률을 낮추는 것입니다",
         "이번 분기 목표는 신규 사용자 확보하고 이탈률을 낮추는 거예요"),
        ("대시보드로 보여주고 싶습니다", "대시보드로 보여주고 싶어요"),
        ("test coverage부터 올리는 게 급합니다", "test coverage부터 올리는 게 급해요"),
        ("다이어그램으로 그려 주십시오", "다이어그램으로 그려 주세요"),
    ]

    private static let extraExamples: [(input: String, formal: String, casual: String)] = [
        // 문장이 아닌 목록은 그대로 둔다. 이 예시가 없던 판은 "장보기 우유 계란 식빵"을 "장보기 목록입니다"로
        // 바꾸며 내용을 지웠다. 빼지 않는다.
        ("견적서 계약서 세금계산서", "견적서, 계약서, 세금계산서", "견적서, 계약서, 세금계산서"),
        // 허락을 구하는 질문. 없으면 정중하게에서 "될까요"가 남는다.
        ("다음 주에 찾아가도 돼", "다음 주에 찾아뵈어도 되겠습니까?", "다음 주에 찾아봬도 될까요?"),
    ]
}
