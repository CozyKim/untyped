import Foundation
import Synchronization
import Testing
@testable import Untyped

/// 서버 대신 부르는 쪽. 받은 요청을 순서대로 기록하고 메서드마다 정해 둔 응답이나 오류를 돌려준다.
private final class FakeLLM: TextRefiner, AudioRefiner {
    private let recorded = Mutex<[String]>([])
    private let refined: Result<String, RefinerError>
    private let transcribed: Result<String, RefinerError>
    private let refinedAudio: Result<String, RefinerError>

    init(
        refine: Result<String, RefinerError> = .success("다듬음"),
        transcribe: Result<String, RefinerError> = .success("원문"),
        refineAudio: Result<String, RefinerError> = .success("다듬음")
    ) {
        refined = refine
        transcribed = transcribe
        refinedAudio = refineAudio
    }

    var requests: [String] { recorded.withLock { $0 } }
    var isAvailable: Bool { get async { true } }

    func refine(_ raw: String, prompt: PromptSpec) async throws -> String {
        recorded.withLock { $0.append("refine:\(prompt.system)") }
        return try refined.get()
    }

    func refine(wav: Data, prompt: PromptSpec) async throws -> String {
        recorded.withLock { $0.append("refineAudio:\(prompt.system)") }
        return try refinedAudio.get()
    }

    func transcribe(wav: Data) async throws -> String {
        recorded.withLock { $0.append("transcribe") }
        return try transcribed.get()
    }
}

private func executor(
    _ llm: FakeLLM, route: RecordingRoute = .frontmost, commands: Bool = true
) -> ModeExecutor {
    var config = AppConfig.defaultConfig
    config.systemPrompt = "규칙"
    config.voiceCommandRules.editEnabled = commands
    config.voiceCommandRules.submitEnabled = commands
    return ModeExecutor(
        mode: ModeResolver.resolve(
            context: RecordingContext(route: route, frontmostAppID: nil, targetAppID: nil), settings: ModeSettings(config)
        ),
        refiner: llm, audioRefiner: llm, timeout: .seconds(5)
    )
}

private let wav = Data([1, 2, 3])
private let translation = "refine:" + TranslationPrompt.spec(for: .english).system

private extension DictationTiming {
    var isLLMAudio: Bool { if case .llmAudio = self { true } else { false } }
    var isApple: Bool { if case .apple = self { true } else { false } }
}

struct ModeExecutorTests {
    // MARK: - Apple 전사

    @Test func transcriptIsRefinedWithTheModePrompt() async {
        let llm = FakeLLM()
        let execution = await executor(llm).run(transcript: "원문", transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .insert(.refined("다듬음"), raw: "원문"))
        #expect(llm.requests == ["refine:규칙"])
        guard case .apple(transcription: .seconds(1), _) = execution.timing else {
            Issue.record("전사와 다듬기 시간을 따로 남겨야 한다: \(execution.timing)")
            return
        }
    }

    @Test func refineFailureKeepsTheTranscript() async {
        let llm = FakeLLM(refine: .failure(.truncated))
        let execution = await executor(llm).run(transcript: "원문", transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .insert(.fallback("원문", .truncated), raw: "원문"))
    }

    @Test func appleOnlyNeverCallsTheServer() async {
        let llm = FakeLLM()
        let execution = await executor(llm).run(transcript: "원문", transcription: .seconds(1), refinesText: false)
        #expect(execution.result == .insert(.transcribed("원문"), raw: "원문"))
        #expect(execution.timing == .appleOnly(transcription: .seconds(1)))
        #expect(llm.requests == [])
    }

    @Test func submitCommandNeedsNoServer() async {
        let llm = FakeLLM()
        let execution = await executor(llm).run(transcript: "보내", transcription: .seconds(1), refinesText: false)
        #expect(execution.result == .command(.submit, raw: "보내"))
        #expect(execution.timing == .appleOnly(transcription: .seconds(1)))
        #expect(llm.requests == [])
    }

    @Test func editModeTurnsTheWholeUtteranceIntoAnInstruction() async {
        let llm = FakeLLM()
        let execution = await executor(llm, route: .edit)
            .run(transcript: "보내", transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .command(.edit("보내"), raw: "보내"))
        #expect(llm.requests == [])
    }

    // MARK: - LLM 오디오

    @Test func audioWithoutCommandsUsesOneRequest() async {
        let llm = FakeLLM()
        let execution = await executor(llm, commands: false).run(wav: wav)
        #expect(execution.result == .insert(.refined("다듬음"), raw: nil))
        #expect(execution.timing.isLLMAudio)
        #expect(llm.requests == ["refineAudio:규칙"])
    }

    @Test func audioWithCommandsTranscribesThenRefines() async {
        let llm = FakeLLM()
        let execution = await executor(llm).run(wav: wav)
        #expect(execution.result == .insert(.refined("다듬음"), raw: "원문"))
        #expect(execution.timing.isLLMAudio)
        #expect(llm.requests == ["transcribe", "refine:규칙"])
    }

    @Test func audioTranscriptSurvivesARefineFailure() async {
        let llm = FakeLLM(refine: .failure(.truncated))
        let execution = await executor(llm).run(wav: wav)
        #expect(execution.result == .insert(.fallback("원문", .truncated), raw: "원문"))
        #expect(execution.timing.isLLMAudio)
    }

    @Test func audioCommandSkipsRefinement() async {
        let llm = FakeLLM(transcribe: .success("보내"))
        let execution = await executor(llm).run(wav: wav)
        #expect(execution.result == .command(.submit, raw: "보내"))
        #expect(execution.timing.isLLMAudio)
        #expect(llm.requests == ["transcribe"])
    }

    @Test func firstAudioRequestFailureInsertsNothing() async {
        let failed = ModeExecution.Result.failed(.failed(detail: "HTTP 400"), raw: nil)

        let twoStep = FakeLLM(transcribe: .failure(.badStatus(400)))
        let transcription = await executor(twoStep).run(wav: wav)
        #expect(transcription.result == failed)
        #expect(transcription.timing.isLLMAudio)
        #expect(twoStep.requests == ["transcribe"])

        let oneStep = FakeLLM(refineAudio: .failure(.badStatus(400)))
        let refinement = await executor(oneStep, commands: false).run(wav: wav)
        #expect(refinement.result == failed)
        #expect(refinement.timing.isLLMAudio)
        #expect(oneStep.requests == ["refineAudio:규칙"])
    }

    // MARK: - 번역

    @Test func translationNeedsTheServerEvenWithoutRefinement() async {
        let llm = FakeLLM(refine: .success("Send."))
        let execution = await executor(llm, route: .translate)
            .run(transcript: "보내", transcription: .seconds(1), refinesText: false)
        #expect(execution.result == .insert(.refined("Send."), raw: "보내"))
        #expect(execution.timing.isApple)
        #expect(llm.requests == [translation])
    }

    @Test func failedTranslationNeverInsertsKorean() async {
        let llm = FakeLLM(refine: .failure(.badStatus(500)))
        let execution = await executor(llm, route: .translate)
            .run(transcript: "원문", transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .failed(.failed(detail: "HTTP 500"), raw: "원문"))
        #expect(execution.timing.isApple)
    }

    @Test func koreanReplyIsNotInserted() async {
        let llm = FakeLLM(refine: .success("회의실을 잡아줘"))
        let execution = await executor(llm, route: .translate)
            .run(transcript: "원문", transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .failed(.notTranslated, raw: "원문"))
    }

    /// 영어 단어가 많이 섞이면 한글이 절반이 안 돼도 원문이 그대로 돌아온 것이다.
    @Test(arguments: [
        ("GitHub Actions workflow에서 deployment pipeline 확인해줘", "GitHub Actions workflow에서 deployment pipeline 확인해줘"),
        ("PR review 끝나면 main branch에 merge 해줘", "PR review 끝나면 main branch에 merge 해줘."),
        ("내일 봐요", "내일 봐요\nSee you tomorrow."),
    ])
    func echoMixedWithEnglishIsNotInserted(source: String, reply: String) async {
        let llm = FakeLLM(refine: .success(reply))
        let execution = await executor(llm, route: .translate)
            .run(transcript: source, transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .failed(.notTranslated, raw: source))
    }

    @Test func aKoreanNameLeftInTheTranslationIsInserted() async {
        let llm = FakeLLM(refine: .success("Please ask 김민수 if the file was sent."))
        let execution = await executor(llm, route: .translate)
            .run(transcript: "김민수 대리한테 자료 보냈는지 물어봐 주세요", transcription: .seconds(1), refinesText: true)
        #expect(execution.result == .insert(
            .refined("Please ask 김민수 if the file was sent."), raw: "김민수 대리한테 자료 보냈는지 물어봐 주세요"
        ))
    }

    @Test func audioTranslationTranscribesFirst() async {
        let llm = FakeLLM(refine: .success("Hello."))
        let execution = await executor(llm, route: .translate).run(wav: wav)
        #expect(execution.result == .insert(.refined("Hello."), raw: "원문"))
        #expect(execution.timing.isLLMAudio)
        #expect(llm.requests == ["transcribe", translation])
    }

    @Test func audioTranslationFailureKeepsTheTranscriptForTheLog() async {
        let llm = FakeLLM(refine: .failure(.truncated))
        let execution = await executor(llm, route: .translate).run(wav: wav)
        #expect(execution.result == .failed(.truncated, raw: "원문"))
        #expect(execution.timing.isLLMAudio)
    }
}
