import Foundation

/// config.json에서 필요한 값만 읽는다. 키는 출력하지 않는다.
struct ServerSettings: Decodable {
    let base_url: URL
    let model: String
    let api_key: String
}

struct Suite {
    let title: String
    let prompt: PromptSpec
    let cases: [String]
    var isTranslation = false
}

let translationCases = [
    "어 내일 아침에 회의실을 아니 오늘 저녁에 회의실을 잡아줘",
    "그 뭐지 배포는 스테이징에 먼저 하고 프로덕션은 그 다음에 해주세요",
    "확인했습니다 감사합니다",
    "김민수 대리한테 자료 보냈는지 물어봐 주세요",
    "이거 세 줄로 요약해줘",
    "보내",
    "제가 지난주에 말씀드린 일정 말인데요 음 금요일까지는 어려울 것 같고 다음 주 화요일 아니 수요일까지 드릴 수 있을 것 같습니다 괜찮으실까요",
    "3시 30분에 2층에서 봐요",
    "피알 리뷰 부탁드려요 어프루브 되면 제가 머지할게요",
    "죄송한데 그건 제 잘못이 아니라 서버 타임아웃 때문이었어요",
    "오늘 날씨 어때",
    "서울역에서 만나서 같이 가자",
    "회비는 2만 5천원이고 7월 8일까지 입금해 주세요",
    "버스가 10시 45분에 출발해요",
    "목요일 아니 금요일 2시에 전화드릴게요",
]

let dictationCases = [
    "어 내일 아침에 회의실을 아니 오늘 저녁에 회의실을 잡아줘",
    "그 뭐지 배포는 스테이징에 먼저 하고 프로덕션은 그 다음에 해주세요",
    "김민수 대리한테 자료 보냈는지 물어봐 주세요",
    "이거 세 줄로 요약해줘",
    "제가 지난주에 말씀드린 일정 말인데요 음 금요일까지는 어려울 것 같고 다음 주 화요일 아니 수요일까지 드릴 수 있을 것 같습니다 괜찮으실까요",
    "3시 30분에 2층에서 봐요",
    "피알 리뷰 부탁드려요 어프루브 되면 제가 머지할게요",
    "죄송한데 그건 제 잘못이 아니라 서버 타임아웃 때문이었어요",
    "회비는 2만 5천원이고 7월 8일까지 입금해 주세요",
    "음 그 그 문서는 어 위키에 위키에 올려뒀어요",
]

let suites: [String: [Suite]] = [
    "dictation": [Suite(
        title: "받아쓰기",
        prompt: PromptSpec(system: RefinementPrompt.defaultSystemPrompt, examples: RefinementPrompt.examples),
        cases: dictationCases
    )],
    "translate": TranslationTarget.allCases.map {
        Suite(title: "번역 → \($0.displayName)", prompt: TranslationPrompt.spec(for: $0), cases: translationCases, isTranslation: true)
    },
]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let names = CommandLine.arguments.count > 1 ? Array(CommandLine.arguments.dropFirst()) : ["dictation", "translate"]
let selected = names.flatMap { name -> [Suite] in
    guard let suite = suites[name] else { fail("모르는 묶음: \(name). dictation 또는 translate를 쓴다") }
    return suite
}

let settingsURL = URL.applicationSupportDirectory.appending(path: "Untyped/config.json")
guard let data = try? Data(contentsOf: settingsURL),
      let settings = try? JSONDecoder().decode(ServerSettings.self, from: data)
else { fail("설정 파일을 읽을 수 없음: \(settingsURL.path)") }
let model = ProcessInfo.processInfo.environment["MODEL"] ?? settings.model
let client = OpenAICompatibleRefiner(
    baseURL: settings.base_url, model: model, apiKey: settings.api_key.isEmpty ? nil : settings.api_key, maxTokens: 900
)

print("모델: \(model)")
var succeeded = 0
for suite in selected {
    print("\n## \(suite.title)\n\n| 원문 | 결과 | 초 |\n|---|---|---|")
    for text in suite.cases {
        let startedAt = ContinuousClock.now
        // 하나씩 보낸다. 겹쳐 보내면 시간이 프롬프트가 아니라 서버 부하를 재게 된다.
        let response = await requestLLMText(timeout: .seconds(15)) { try await client.refine(text, prompt: suite.prompt) }
        let seconds = (ContinuousClock.now - startedAt) / .seconds(1)
        let result = switch response {
        case .text(let output):
            (suite.isTranslation && TranslationPrompt.isUntranslated(output, source: text) ? "[번역 안 됨] " : "")
                + output.replacingOccurrences(of: "\n", with: " ⏎ ")
        case .failed(.failed(let detail)):
            "[실패] \(detail)"
        case .failed(let reason):
            "[실패] \(reason.label(for: suite.isTranslation ? "번역" : "다듬기"))"
        }
        if case .text = response { succeeded += 1 }
        print("| \(text) | \(result) | \(String(format: "%.1f", seconds)) |")
    }
}
if succeeded == 0 { fail("\n모든 요청이 실패했다. 서버 주소, 모델 이름, API 키를 확인한다") }
