import Foundation

/// 같은 입력창으로 보내더라도 녹음을 시작한 키와 의도를 별도로 기억한다.
enum RecordingRoute: CaseIterable, Hashable, Sendable {
    case frontmost, targetApp, edit, literal

    var destination: InsertDestination { self == .targetApp ? .targetApp : .frontmost }

    var displayName: String {
        switch self {
        case .frontmost: "기본 받아쓰기"
        case .targetApp: "앱으로 보내기"
        case .edit: "수정 전용"
        case .literal: "일반 받아쓰기 전용"
        }
    }
}

/// 녹음 시작 때 한 번 찍는 프롬프트와 명령 규칙. 녹음 중 저장한 설정이나 키 이어받기가 이 값을 바꾸지 않는다.
struct ModeSettings: Equatable, Sendable {
    let dictationPrompt: PromptSpec
    /// 음성 명령이 꺼져 있거나 수정·전송이 모두 꺼져 있으면 nil. 값은 normalized를 거친 것이다.
    let commandRules: VoiceCommandRules?

    init(_ config: AppConfig) {
        dictationPrompt = config.dictationPrompt
        let rules = config.voiceCommandRules
        let recognizes = config.voiceCommandsEnabled && (rules.editEnabled || rules.submitEnabled)
        commandRules = recognizes ? rules.normalized : nil
    }
}

/// 이번 녹음을 어떻게 처리할지. 키를 누를 때 정하고, 다른 키가 녹음을 이어받을 때만 같은 설정으로 다시 정한다.
struct RecordingMode: Equatable, Sendable {
    enum Task: Equatable, Sendable { case dictate, edit }

    let task: Task
    /// 받아쓰기 요청과 예열에 쓴다. 수정 요청의 프롬프트는 VoiceEditPrompt가 만든다.
    let prompt: PromptSpec
    /// nil이면 음성 명령을 인식하지 않는다.
    let commandRules: VoiceCommandRules?
    let permitsAutomaticReturn: Bool

    /// 명령을 가려내려면 다듬지 않은 전사문이 먼저 필요하다.
    var needsRawTranscript: Bool { task == .edit || commandRules != nil }

    func command(for text: String) -> VoiceCommand? {
        switch task {
        case .edit:
            // 전용 키에서는 '보내'도 수정 지시의 본문이다. 음성 명령 설정과 독립이다.
            return .edit(text)
        case .dictate:
            return commandRules.flatMap { VoiceCommand.parse(text, rules: $0) }
        }
    }
}

enum ModeResolver {
    static func resolve(route: RecordingRoute, settings: ModeSettings) -> RecordingMode {
        switch route {
        case .frontmost, .targetApp:
            RecordingMode(
                task: .dictate, prompt: settings.dictationPrompt,
                commandRules: settings.commandRules, permitsAutomaticReturn: true
            )
        case .literal:
            RecordingMode(
                task: .dictate, prompt: settings.dictationPrompt,
                commandRules: nil, permitsAutomaticReturn: false
            )
        case .edit:
            RecordingMode(
                task: .edit, prompt: settings.dictationPrompt,
                commandRules: nil, permitsAutomaticReturn: false
            )
        }
    }
}
