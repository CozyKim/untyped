import Foundation

/// 같은 입력창으로 보내더라도 녹음을 시작한 키와 의도를 별도로 기억한다.
enum RecordingRoute: CaseIterable, Hashable, Sendable {
    case frontmost, targetApp, edit, literal, translate

    var destination: InsertDestination { self == .targetApp ? .targetApp : .frontmost }

    var displayName: String {
        switch self {
        case .frontmost: "기본 받아쓰기"
        case .targetApp: "앱으로 보내기"
        case .edit: "AI 수정"
        case .literal: "일반 받아쓰기 전용"
        case .translate: "번역 전용"
        }
    }
}

/// 키를 누른 순간의 사실. 녹음 중에 다른 앱으로 옮겨 가도 바뀌지 않는다.
struct RecordingContext: Equatable, Sendable {
    let route: RecordingRoute
    /// 결과가 들어갈 앱. 앱으로 보내기는 지금 보고 있는 앱이 아니라 대상 앱이다.
    let appBundleID: String?
    /// 입력창에 선택한 글이 있는지. AI 수정 키만 본다.
    let hasSelection: Bool

    init(route: RecordingRoute, frontmostAppID: String?, targetAppID: String?, hasSelection: Bool = false) {
        self.route = route
        self.hasSelection = hasSelection
        appBundleID = switch route.destination {
        case .frontmost: frontmostAppID
        case .targetApp: targetAppID
        }
    }
}

/// 녹음 시작 때 한 번 찍는 프롬프트, 앱별 말투, 명령 규칙, 번역할 언어. 녹음 중 저장한 설정이나 키 이어받기가 이 값을 바꾸지 않는다.
struct ModeSettings: Equatable, Sendable {
    let dictationPrompt: PromptSpec
    let tonePrompts: [Tone: PromptSpec]
    /// bundle ID별 말투. 다듬지 않는 전사 방식에서는 말투를 맞출 수 없으므로 비운다.
    let appTones: [String: Tone]
    /// 음성 명령이 꺼져 있거나 수정·전송이 모두 꺼져 있으면 nil. 값은 normalized를 거친 것이다.
    let commandRules: VoiceCommandRules?
    let translationTarget: TranslationTarget

    init(_ config: AppConfig) {
        dictationPrompt = config.dictationPrompt
        tonePrompts = Dictionary(uniqueKeysWithValues: Tone.allCases.map { ($0, config.tonePrompt($0)) })
        appTones = config.transcriptionBackend.refinesText
            ? Dictionary(config.appTones.map { ($0.bundleID, $0.tone) }, uniquingKeysWith: { first, _ in first })
            : [:]
        translationTarget = config.translateTarget
        let rules = config.voiceCommandRules
        let recognizes = config.voiceCommandsEnabled && (rules.editEnabled || rules.submitEnabled)
        commandRules = recognizes ? rules.normalized : nil
    }
}

/// 이번 녹음을 어떻게 처리할지. 키를 누를 때 정하고, 다른 키가 녹음을 이어받을 때만 같은 설정으로 다시 정한다.
struct RecordingMode: Equatable, Sendable {
    enum Task: Equatable, Sendable {
        /// tone이 nil이면 지금까지의 받아쓰기 그대로다.
        case dictate(tone: Tone?)
        case edit
        /// 선택한 글만 지시대로 다시 쓴다.
        case rewrite
        case translate(TranslationTarget)
    }

    let task: Task
    /// 받아쓰기·번역 요청과 예열에 쓴다. 수정 요청의 프롬프트는 VoiceEditPrompt와 RewritePrompt가 만든다.
    let prompt: PromptSpec
    /// nil이면 음성 명령을 인식하지 않는다.
    let commandRules: VoiceCommandRules?
    let permitsAutomaticReturn: Bool

    /// 오버레이와 로그에 보일 이름. 기본 받아쓰기는 표시하지 않으므로 nil이다.
    var label: String? {
        switch task {
        case .dictate(let tone): tone?.displayName
        case .edit: "AI 수정"
        case .rewrite: "AI 수정 · 선택한 글"
        case .translate(let target): "번역 → \(target.displayName)"
        }
    }

    /// 명령을 받을 수 있어 입력창을 기억해야 하는지. 번역은 명령을 받지 않으므로 입력창을 읽지 않는다.
    var acceptsCommands: Bool { task == .edit || task == .rewrite || commandRules != nil }

    /// 다듬지 않은 전사문이 먼저 필요한지. 명령을 가려낼 때와, 번역이 실패해도 원문을 로그에 남길 때다.
    var needsRawTranscript: Bool {
        if case .translate = task { return true }
        return acceptsCommands
    }

    /// 전사 방식과 상관없이 LLM이 필요한지. Apple 음성 인식만 쓰는 설정에서도 서버에 요청한다.
    var requiresLLM: Bool {
        switch task {
        case .dictate: false
        case .edit, .rewrite, .translate: true
        }
    }

    func command(for text: String) -> VoiceCommand? {
        switch task {
        case .edit:
            // 전용 키에서는 '보내'도 수정 지시의 본문이다. 음성 명령 설정과 독립이다.
            return .edit(text)
        case .rewrite:
            return .rewrite(text)
        case .dictate:
            return commandRules.flatMap { VoiceCommand.parse(text, rules: $0) }
        case .translate:
            return nil
        }
    }
}

enum ModeResolver {
    static func resolve(context: RecordingContext, settings: ModeSettings) -> RecordingMode {
        switch context.route {
        case .frontmost, .targetApp:
            dictation(for: context, settings: settings, commandRules: settings.commandRules, permitsAutomaticReturn: true)
        case .literal:
            dictation(for: context, settings: settings, commandRules: nil, permitsAutomaticReturn: false)
        case .edit:
            RecordingMode(
                task: context.hasSelection ? .rewrite : .edit, prompt: settings.dictationPrompt,
                commandRules: nil, permitsAutomaticReturn: false
            )
        case .translate:
            RecordingMode(
                task: .translate(settings.translationTarget),
                prompt: TranslationPrompt.spec(for: settings.translationTarget),
                commandRules: nil, permitsAutomaticReturn: false
            )
        }
    }

    private static func dictation(
        for context: RecordingContext, settings: ModeSettings,
        commandRules: VoiceCommandRules?, permitsAutomaticReturn: Bool
    ) -> RecordingMode {
        let tone = context.appBundleID.flatMap { settings.appTones[$0] }
        return RecordingMode(
            task: .dictate(tone: tone),
            prompt: tone.flatMap { settings.tonePrompts[$0] } ?? settings.dictationPrompt,
            commandRules: commandRules, permitsAutomaticReturn: permitsAutomaticReturn
        )
    }
}
