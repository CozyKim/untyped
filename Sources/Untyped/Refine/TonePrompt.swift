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
            customSystemPrompt + "\n문장 끝은 \(tone.ending)로 맞춘다. 뜻과 말하는 주체(요청·명령·질문·서술)는 바꾸지 않는다."
        } else {
            RefinementPrompt.systemPrompt(
                lastRule: "문장부호와 띄어쓰기를 정리하고, 문장 끝을 \(tone.ending)로 맞춘다. 뜻과 말하는 주체(요청·명령·질문·서술)와 그 외의 내용은 바꾸지 않는다."
            )
        }
        return PromptSpec(system: system, examples: includeExamples ? examples(for: tone) : [])
    }

    /// 직접 고친 프롬프트에도 말투에 맞춘 예시를 쓴다. 지시 한 줄만 붙이고 기존 예시를 두면 예시의 말투를 따라가
    /// 지시가 거의 듣지 않는다. 바꿀 때는 Scripts/evaluate-prompts.sh tone으로 확인한다.
    private static func examples(for tone: Tone) -> [PromptSpec.Example] {
        examples.map { example in
            let output = switch tone {
            case .formal: example.formal
            case .casual: example.casual
            }
            return PromptSpec.Example(input: example.input, output: output)
        }
    }

    /// 앞의 열은 `RefinementPrompt.examples`와 원문과 순서가 같다. 그쪽을 바꾸면 여기도 함께 바꾼다.
    private static let examples: [(input: String, formal: String, casual: String)] = [
        ("어 내일 아침에 자료를 보내드릴게요 아니 오늘 저녁에 자료를 보내드릴게요",
         "오늘 저녁에 자료를 보내드리겠습니다",
         "오늘 저녁에 자료를 보내드릴게요"),
        ("그 뭐지 그 회의실을 음 3층으로 잡아줘",
         "회의실을 3층으로 잡아 주십시오",
         "회의실을 3층으로 잡아 주세요"),
        ("보고서는 김 대리가 쓰고 발표는 이 과장이 하기로 했는데 아니 발표도 김 대리가 합니다",
         "보고서는 김 대리가 쓰고 발표도 김 대리가 합니다",
         "보고서는 김 대리가 쓰고 발표도 김 대리가 해요"),
        ("제플로이는 스테이징에 먼저 하고 프로덕션은 그 다음에 하고 로그도 체크해주세요",
         "deploy는 staging에 먼저 하고 production은 그 다음에 하고 log도 확인해 주십시오",
         "deploy는 staging에 먼저 하고 production은 그 다음에 하고 log도 확인해 주세요"),
        ("이번 분기 목표는 신규 사용자 확보하고 이탈률을 낮추는 겁니다",
         "이번 분기 목표는 신규 사용자 확보하고 이탈률을 낮추는 것입니다",
         "이번 분기 목표는 신규 사용자 확보하고 이탈률을 낮추는 거예요"),
        ("엑셀로 정리하려고 했는데 아 아니다 그게 아니라 대시보드로 보여주고 싶어",
         "대시보드로 보여주고 싶습니다",
         "대시보드로 보여주고 싶어요"),
        ("배포 자동화를 먼저 하려고 했거든 아 아니다 그게 아니라 테스트 커버리지부터 올리는 게 급해",
         "test coverage부터 올리는 게 급합니다",
         "test coverage부터 올리는 게 급해요"),
        ("그 다 다이얼 다 다이어그램으로 그려줘 그려줘",
         "다이어그램으로 그려 주십시오",
         "다이어그램으로 그려 주세요"),
        ("부서에서 보낸 메일이 왜 안 오지 부서가 아니라 본사",
         "본사에서 보낸 메일이 왜 오지 않습니까?",
         "본사에서 보낸 메일이 왜 안 오죠?"),
        ("자동화로 교체하는 게 아니라 수동 확인도 같이 해야 하는 거 아니야?",
         "자동화로 교체하는 게 아니라 수동 확인도 같이 해야 하는 것 아닙니까?",
         "자동화로 교체하는 게 아니라 수동 확인도 같이 해야 하는 거 아니에요?"),
        // "-습니다"로 말한 문장. 없으면 편하게에서 "-겠습니다"와 "부탁드립니다"가 자주 남는다.
        ("자료 검토 부탁드립니다 끝나면 제가 정리하겠습니다",
         "자료 검토 부탁드립니다, 끝나면 제가 정리하겠습니다",
         "자료 검토 부탁드려요, 끝나면 제가 정리할게요"),
        // 문장이 아닌 목록은 그대로 둔다. 이 예시가 없던 판은 "장보기 우유 계란 식빵"을 "장보기 목록입니다"로
        // 바꾸며 내용을 지웠다. 빼지 않는다.
        ("견적서 계약서 세금계산서",
         "견적서, 계약서, 세금계산서",
         "견적서, 계약서, 세금계산서"),
        // 허락을 구하는 질문. 없으면 정중하게에서 "될까요"가 남는다.
        ("다음 주에 찾아가도 돼",
         "다음 주에 찾아뵈어도 되겠습니까?",
         "다음 주에 찾아봬도 될까요?"),
        // 짧은 명령·요청. 없으면 편하게에서 "진행할게요"처럼 말하는 주체가 바뀐다.
        ("일단 먼저 진행해",
         "일단 먼저 진행해 주십시오",
         "일단 먼저 진행해 주세요"),
    ]
}
