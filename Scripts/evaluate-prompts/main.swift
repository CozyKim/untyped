import Foundation

/// config.json에서 필요한 값만 읽는다. 키와 직접 고친 프롬프트는 출력하지 않는다.
struct ServerSettings: Decodable {
    let base_url: URL
    let model: String
    let api_key: String
    let system_prompt: String?
    let include_examples: Bool?
}

struct Suite {
    let title: String
    let prompt: PromptSpec
    let cases: [String]
    var isTranslation = false
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let settingsURL = URL.applicationSupportDirectory.appending(path: "Untyped/config.json")
guard let data = try? Data(contentsOf: settingsURL),
      let settings = try? JSONDecoder().decode(ServerSettings.self, from: data)
else { fail("설정 파일을 읽을 수 없음: \(settingsURL.path)") }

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
    "웹 검색 대신 실거래 API로 교체하는 게 아니라 실거래 API도 겸해서 같이 봐줘.",
    "그림에서 파는 게 훨씬 저렴한 이유는 뭐지 그림이 아니라 크림.",
    "오픈 AI 가 아니라 오픈 바이킹 바이킹.",
    "링크도 보내줘.",
    "그래 진행해.",
    "그럼 코드상으로 크게 바뀐 게 없겠네?",
    "그냥 어사이드로 로그인하는 방식으로 바꾸면 안 되나?",
    "안녕 지금 이건 테스트야.",
    "세로 빌드에서 빌드 해서 지금 쓰고 있는 앱을 교체시켜줘.",
    "프리필 속도도 간단하게 좀 둘이 비교해 줘.",
    "1번 테스트 해 봐.",
    "첫 번째 추천 말고 1번 추천으로 세팅 해줘.",
    "1번 로고 확인해 봐.",
    "현재까지 사인 로고들을 보고 확인해봐.",
    "오픈 바이킹에 무슨 내용 저장되어 있어?",
    "고스티에서는 왜 안 되는 거예요 고스티에서도 하고 싶은데. 고스트가 아니라 고스티",
    "에이치씨를 통해서 워크트리를 만드는 방법 알려줘.",
    "그럼 그 설정대로 톰 엘 파일에 적용 해 줘.",
    "워크트리 관련 기능이 제대로 동작 나는데 코덱스한테 물어 보고 고치라고 해봐",
]

/// 반말, "-습니다"로 말한 문장, 목록, 짧은 대답을 섞는다. 문장이 아닌 말의 내용이 남는지도 함께 본다.
let toneCases = [
    "내일 회의실 좀 잡아줘",
    "어 오늘 저녁에 보고서 보낼게 아니 내일 아침에 보낼게",
    "이거 언제까지 하면 돼",
    "김민수 대리가 자료 보냈다고 했어",
    "서버가 죽어서 재시작했어 지금은 괜찮아",
    "피알 리뷰 부탁해 어프루브되면 내가 머지할게",
    "확인했어요 감사합니다",
    "3시 30분에 2층에서 보자",
    "회비는 2만 5천원이고 7월 8일까지 입금해줘",
    "그건 내 잘못이 아니라 서버 타임아웃 때문이었어",
    "장보기 우유 계란 식빵",
    "회의록 공유 일정 확인 발표 준비",
    "네",
    "오늘 회의 끝나고 잠깐 얘기할 수 있을까",
    "할 일 첫째 견적 보내기 둘째 계약서 검토",
    "버스가 10시 45분에 출발한대",
    "제가 지난주에 말씀드린 일정은 금요일까지 어려울 것 같아요 다음 주 수요일까지 드려도 될까요",
    "내일까지 자료를 보내드리겠습니다",
    "설정을 바꾸고 다시 시도하겠습니다",
    "피알 리뷰 부탁드립니다 어프루브되면 제가 머지하겠습니다",
    "공유드립니다 의견 있으시면 알려 주시기 바랍니다",
    "그래 진행해.",
    "이어서 진행",
    "링크도 보내줘.",
    "내일까지 자료 보내줘 확인하고 연락할게",
]

/// 【】가 선택한 글이다.
let rewriteCases = [
    ("김민수 대리님 안녕하세요.\n【지난주에 말한 견적서 아직 안 왔는데 언제 줄 수 있어요?】\n금요일까지는 받아야 돼요.", "좀 더 정중하게 바꿔줘"),
    ("자료 잘 받았어요. 【금요일까지는 받아야 돼요. 그날 결재 올려야 하거든요.】 감사합니다.", "한 문장으로 줄여줘"),
    ("자료 잘 받았어요. 【감사합니다.】", "이거 지워줘"),
    ("회의록 공유드립니다. 【내일 뵈요. 오랫만에 보네요.】", "맞춤법 고쳐줘"),
    ("【준비물은 노트북 충전기 필기구 그리고 신분증입니다.】 9시까지 오세요.", "목록으로 바꿔줘"),
    ("【내일 3시】에 회의실을 예약해 주세요.", "모레 5시로 바꿔줘"),
    ("【이 문서를 세 줄로 요약해줘.】 끝나면 나한테 알려줘.", "정중하게 바꿔줘"),
    ("【오늘 날씨 어때?】 우산 챙겨야 하나?", "영어로 바꿔줘"),
    ("광고 예산을 2천만 원 늘렸고, 가입 전환율은 3.2%에서 4.1%로 올랐습니다. 【다만 이탈률은 그대로라서 다음 분기에는 온보딩 화면을 고칠 계획입니다.】", "좀 더 자신감 있게 써줘"),
    ("그는 【\"그건 제 잘못이 아니에요\"라고 했다.\n경로는 C:\\temp 이다 😀】", "존댓말로 바까줘"),
    ("【let user_name = getName()】\nprint(user_name)", "변수 이름을 userName으로 바꿔줘"),
    ("확인했습니다. 진행하겠습니다. 【확인했습니다.】", "끝에 감사 인사 넣어줘"),
    ("비용은 【2만 5천원】이고 7월 8일까지 입금해 주세요.", "3만원으로"),
    // 긴 글에서 빠지는 항목이 없는지, 몇 초가 걸리는지 본다.
    ("【" + (1...40).map { "\($0)번 항목은 담당자가 \($0 * 3)일까지 확인하고 알려줘." }.joined(separator: " ") + "】", "정중한 말투로 바꿔줘"),
]

/// 기본 프롬프트와, 직접 고친 프롬프트가 있으면 그것으로도 돌린다.
var dictationSuites = [Suite(
    title: "받아쓰기 · 기본 프롬프트",
    prompt: PromptSpec(system: RefinementPrompt.defaultSystemPrompt, examples: RefinementPrompt.examples),
    cases: dictationCases
)]
if let custom = settings.system_prompt {
    dictationSuites.append(Suite(
        title: "받아쓰기 · 직접 고친 프롬프트",
        prompt: PromptSpec(
            system: custom,
            examples: (settings.include_examples ?? true) ? RefinementPrompt.examples : []
        ),
        cases: dictationCases
    ))
}

/// 기본 프롬프트와, 직접 고친 프롬프트가 있으면 그것으로도 돌린다. 말투를 넣는 방법이 서로 다르다.
let toneSuites = Tone.allCases.flatMap { tone in
    var suites = [Suite(
        title: "\(tone.displayName) · 기본 프롬프트",
        prompt: TonePrompt.spec(for: tone, customSystemPrompt: nil, includeExamples: true),
        cases: toneCases
    )]
    if let custom = settings.system_prompt {
        suites.append(Suite(
            title: "\(tone.displayName) · 직접 고친 프롬프트",
            prompt: TonePrompt.spec(
                for: tone, customSystemPrompt: custom, includeExamples: settings.include_examples ?? true
            ),
            cases: toneCases
        ))
    }
    return suites
}

let suites: [String: [Suite]] = [
    "dictation": dictationSuites,
    "translate": TranslationTarget.allCases.map {
        Suite(title: "번역 → \($0.displayName)", prompt: TranslationPrompt.spec(for: $0), cases: translationCases, isTranslation: true)
    },
    "tone": toneSuites,
]

let names = CommandLine.arguments.count > 1 ? Array(CommandLine.arguments.dropFirst()) : ["dictation", "translate", "tone", "rewrite"]
let selected = names.filter { $0 != "rewrite" }.flatMap { name -> [Suite] in
    guard let suite = suites[name] else { fail("모르는 묶음: \(name). dictation, translate, tone, rewrite 중에서 쓴다") }
    return suite
}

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
/// 바뀐 자리를 【】로 감싼 전체 글을 돌려준다. 선택하지 않은 글을 끌어왔는지 바로 보인다.
func rewritten(_ marked: String, instruction: String) async throws -> String {
    let parts = marked.components(separatedBy: ["【", "】"])
    let selection = try VoiceSelection(
        text: parts.joined(), range: NSRange(location: parts[0].utf16.count, length: parts[1].utf16.count), reported: parts[1]
    )
    let timeout = rewriteTimeout(base: .seconds(15), selectedLength: selection.selected.count)
    switch await requestLLMText(timeout: timeout, { try await client.rewrite(selection, instruction: instruction) }) {
    case .failed(.failed(let detail)): return "[실패] \(detail)"
    case .failed(let reason): return "[실패] \(reason.label)"
    case .text(let json):
        let replacement = try VoiceEditPlan.replacing(selection, with: json).patches[0].replacement
        return parts[0] + "【" + replacement + "】" + parts[2]
    }
}

if names.contains("rewrite") {
    print("\n## 선택한 글 다시 쓰기\n\n| 지시 | 결과 | 초 |\n|---|---|---|")
    for (marked, instruction) in rewriteCases {
        let startedAt = ContinuousClock.now
        let result: String
        do { result = try await rewritten(marked, instruction: instruction) }
        catch { result = "[실패] \(error.localizedDescription)" }
        let seconds = (ContinuousClock.now - startedAt) / .seconds(1)
        if !result.hasPrefix("[실패]") { succeeded += 1 }
        print("| \(instruction) | \(result.replacingOccurrences(of: "\n", with: " ⏎ ")) | \(String(format: "%.1f", seconds)) |")
    }
}
if succeeded == 0 { fail("\n모든 요청이 실패했다. 서버 주소, 모델 이름, API 키를 확인한다") }
