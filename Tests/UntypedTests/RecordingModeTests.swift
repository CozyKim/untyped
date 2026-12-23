import Foundation
import Testing
@testable import Untyped

private func mode(
    _ route: RecordingRoute, app: String? = nil, target: String? = nil, selection: Bool = false,
    _ change: (inout AppConfig) -> Void = { _ in }
) -> RecordingMode {
    var config = AppConfig.defaultConfig
    change(&config)
    return resolve(route, ModeSettings(config), app: app, target: target, selection: selection)
}

private func resolve(
    _ route: RecordingRoute, _ settings: ModeSettings, app: String? = nil, target: String? = nil, selection: Bool = false
) -> RecordingMode {
    ModeResolver.resolve(
        context: RecordingContext(route: route, frontmostAppID: app, targetAppID: target, hasSelection: selection),
        settings: settings
    )
}

private let tones = [AppTone(bundleID: "mail", tone: .formal), AppTone(bundleID: "chat", tone: .casual)]

struct RecordingModeTests {
    @Test func literalRouteNeverRecognizesCommandsOrSubmits() {
        let literal = mode(.literal)
        #expect(literal.command(for: "보내") == nil)
        #expect(literal.command(for: "수정, 내일을 오늘로") == nil)
        #expect(!literal.needsRawTranscript)
        #expect(!literal.permitsAutomaticReturn)
        #expect(RecordingRoute.literal.destination == .frontmost)
    }

    @Test func editRouteRequiresNoCommandAndCannotSubmit() {
        let edit = mode(.edit) { $0.voiceCommandsEnabled = false }
        #expect(edit.command(for: "내일을 오늘로 바꿔") == .edit("내일을 오늘로 바꿔"))
        #expect(edit.command(for: "보내") == .edit("보내"))
        #expect(edit.needsRawTranscript)
        #expect(!edit.permitsAutomaticReturn)
        #expect(RecordingRoute.edit.destination == .frontmost)
    }

    @Test func automaticRulesAreSnapshottedPerRecording() {
        var config = AppConfig.defaultConfig
        config.voiceCommandRules.editPhrases = ["고쳐"]
        let settings = ModeSettings(config)
        config.voiceCommandRules.editPhrases = ["수정"]
        let dictation = resolve(.frontmost, settings)
        #expect(dictation.command(for: "고쳐, 마지막 문장을 지워") == .edit("마지막 문장을 지워"))
        #expect(dictation.command(for: "수정, 마지막 문장을 지워") == nil)
        #expect(dictation.command(for: "보내") == .submit)
        #expect(dictation.permitsAutomaticReturn)
    }

    @Test func disabledRecognitionKeepsWordsAsDictation() {
        let target = mode(.targetApp) { $0.voiceCommandsEnabled = false }
        #expect(target.permitsAutomaticReturn)
        #expect(target.command(for: "보내") == nil)
        #expect(!target.needsRawTranscript)
        #expect(RecordingRoute.targetApp.destination == .targetApp)
    }

    @Test func unrelatedRecordingKeysCannotEndAnEditSession() {
        let now = ContinuousClock.now
        let (state, _) = reduce(.idle, .keyDown, from: .edit, now: now, threshold: .zero)
        let (unchanged, effect) = reduce(state, .keyUp, from: .literal, now: now, threshold: .zero)
        #expect(unchanged == state)
        #expect(effect == .none)
        let (processing, stop) = reduce(state, .keyUp, from: .edit, now: now, threshold: .zero)
        #expect(processing == .processing)
        #expect(stop == .stopCaptureAndProcess(.edit))
    }

    @Test func savingAPromptMidRecordingDoesNotChangeTheSnapshot() {
        var config = AppConfig.defaultConfig
        config.systemPrompt = "처음"
        let settings = ModeSettings(config)
        config.systemPrompt = "나중"
        #expect(resolve(.frontmost, settings).prompt.system == "처음")
        #expect(ModeSettings(config).dictationPrompt.system == "나중")
    }

    @Test(arguments: [RecordingRoute.frontmost, .targetApp, .edit, .literal])
    func dictationKeysUseTheConfiguredPrompt(route: RecordingRoute) {
        #expect(mode(route) { $0.systemPrompt = "직접 고친 프롬프트" }.prompt.system == "직접 고친 프롬프트")
    }

    @Test func takingOverARecordingChangesTheTaskButKeepsTheSnapshot() {
        var config = AppConfig.defaultConfig
        config.systemPrompt = "처음"
        config.voiceCommandRules.editPhrases = ["고쳐"]
        let settings = ModeSettings(config)
        let edit = resolve(.edit, settings)
        #expect(edit.task == .edit)
        #expect(edit.prompt.system == "처음")
        let target = resolve(.targetApp, settings)
        #expect(target.command(for: "고쳐, 마지막 문장을 지워") == .edit("마지막 문장을 지워"))
    }

    @Test func translationIgnoresDictationPromptAndCommands() {
        let translate = mode(.translate) {
            $0.systemPrompt = "직접 고친 프롬프트"
            $0.includeExamples = false
            $0.translateTarget = .japanese
        }
        #expect(translate.task == .translate(.japanese))
        #expect(translate.prompt == TranslationPrompt.spec(for: .japanese))
        #expect(translate.command(for: "보내") == nil)
        #expect(translate.command(for: "수정, 내일을 오늘로") == nil)
        #expect(!translate.acceptsCommands)
        #expect(translate.needsRawTranscript)
        #expect(translate.requiresLLM)
        #expect(!translate.permitsAutomaticReturn)
        #expect(RecordingRoute.translate.destination == .frontmost)
    }

    @Test(arguments: [RecordingRoute.frontmost, .literal])
    func listedAppGetsItsTone(route: RecordingRoute) {
        let mail = mode(route, app: "mail") { $0.appTones = tones; $0.systemPrompt = "내 규칙" }
        #expect(mail.task == .dictate(tone: .formal))
        #expect(mail.prompt == TonePrompt.spec(for: .formal, customSystemPrompt: "내 규칙", includeExamples: true))
        #expect(mail.label == "정중하게")
        #expect(!mail.requiresLLM)
    }

    @Test(arguments: ["notes", nil])
    func unlistedAppKeepsTheDefaultPrompt(app: String?) {
        let plain = mode(.frontmost, app: app) { $0.appTones = tones }
        #expect(plain.task == .dictate(tone: nil))
        #expect(plain.prompt == AppConfig.defaultConfig.dictationPrompt)
        #expect(plain.label == nil)
    }

    @Test func sendToAppUsesTheTargetAppsTone() {
        let sent = mode(.targetApp, app: "mail", target: "chat") { $0.appTones = tones }
        #expect(sent.task == .dictate(tone: .casual))
    }

    @Test func editAndTranslationIgnoreTones() {
        #expect(mode(.edit, app: "mail") { $0.appTones = tones }.label == "AI 수정")
        #expect(mode(.translate, app: "mail") { $0.appTones = tones }.prompt == TranslationPrompt.spec(for: .english))
    }

    /// 다듬지 않는 방식에서는 말투를 맞출 수 없으므로 표시도 하지 않는다.
    @Test func appleOnlyHasNoTone() {
        let plain = mode(.frontmost, app: "mail") { $0.appTones = tones; $0.transcriptionBackend = .appleOnly }
        #expect(plain.task == .dictate(tone: nil))
        #expect(plain.label == nil)
    }

    @Test func onlySpecialModesAreLabelled() {
        #expect(mode(.frontmost).label == nil)
        #expect(mode(.targetApp).label == nil)
        #expect(mode(.literal).label == nil)
        #expect(mode(.edit).label == "AI 수정")
        #expect(mode(.translate) { $0.translateTarget = .simplifiedChinese }.label == "번역 → 중국어 간체")
    }

    @Test func savingATargetMidRecordingDoesNotChangeTheSnapshot() {
        var config = AppConfig.defaultConfig
        config.translateTarget = .japanese
        let settings = ModeSettings(config)
        config.translateTarget = .english
        #expect(resolve(.translate, settings).task == .translate(.japanese))
    }

    @Test func enabledCommandsWithNoActiveRuleBehaveLikeNoCommands() {
        let quiet = mode(.frontmost) {
            $0.voiceCommandRules.editEnabled = false
            $0.voiceCommandRules.submitEnabled = false
        }
        #expect(quiet.commandRules == nil)
        #expect(!quiet.needsRawTranscript)
        #expect(quiet.command(for: "보내") == nil)
    }

    @Test func editKeyRewritesWhenTextIsSelected() {
        let rewrite = mode(.edit, selection: true)
        #expect(rewrite.task == .rewrite)
        #expect(rewrite.label == "AI 수정 · 선택한 글")
        #expect(rewrite.requiresLLM && rewrite.acceptsCommands && !rewrite.permitsAutomaticReturn)
        #expect(rewrite.command(for: "보내") == .rewrite("보내"))
        #expect(rewrite.prompt == mode(.edit).prompt)
        #expect(mode(.edit).task == .edit)
    }

    @Test(arguments: [RecordingRoute.frontmost, .targetApp, .literal, .translate])
    func otherKeysIgnoreTheSelection(route: RecordingRoute) {
        #expect(mode(route, selection: true) == mode(route))
    }
}
