import Foundation

struct ModeExecution: Sendable {
    enum Result: Equatable, Sendable {
        /// raw가 nil이면 오디오를 한 요청으로 다듬어 원문이 없다.
        case insert(RefineOutcome, raw: String?)
        case command(VoiceCommand, raw: String)
        /// 넣을 것이 없다. 원문을 얻기 전에 실패한 경우다.
        case failed(FallbackReason)
    }

    let result: Result
    /// 로그에 남길 단계별 소요 시간. 어느 단계가 느렸는지 로그만 보고 가릴 수 있어야 한다.
    let timing: DictationTiming
}

/// 마이크도 입력창도 모른다. 전사문이나 오디오를 모드대로 처리한 결과만 돌려준다.
struct ModeExecutor: Sendable {
    let mode: RecordingMode
    let refiner: any TextRefiner
    let audioRefiner: any AudioRefiner
    /// 요청마다 따로 적용한다.
    let timeout: Duration

    /// Apple 전사 두 경로. refinesText가 false면 LLM을 부르지 않는다.
    func run(transcript: String, transcription: Duration, refinesText: Bool) async -> ModeExecution {
        if let command = mode.command(for: transcript) {
            return ModeExecution(
                result: .command(command, raw: transcript), timing: .appleOnly(transcription: transcription)
            )
        }
        guard refinesText else {
            return ModeExecution(
                result: .insert(.transcribed(transcript), raw: transcript),
                timing: .appleOnly(transcription: transcription)
            )
        }
        let startedAt = ContinuousClock.now
        let outcome = await refine(transcript)
        return ModeExecution(
            result: .insert(outcome, raw: transcript),
            timing: .apple(transcription: transcription, refinement: .now - startedAt)
        )
    }

    /// LLM 오디오 경로. 첫 요청이 실패하면 넣을 원문이 없다. Apple 전사로 몰래 대체하지 않는다 —
    /// 사용자가 그 경로를 끈 것이다.
    func run(wav: Data) async -> ModeExecution {
        let startedAt = ContinuousClock.now
        let result = await process(wav)
        return ModeExecution(result: result, timing: .llmAudio(request: .now - startedAt))
    }

    private func process(_ wav: Data) async -> ModeExecution.Result {
        let response = await requestLLMText(timeout: timeout) {
            if mode.needsRawTranscript { return try await audioRefiner.transcribe(wav: wav) }
            return try await audioRefiner.refine(wav: wav, prompt: mode.prompt)
        }
        switch response {
        case .failed(let reason):
            return .failed(reason)
        case .text(let text):
            guard mode.needsRawTranscript else { return .insert(.refined(text), raw: nil) }
            if let command = mode.command(for: text) { return .command(command, raw: text) }
            return .insert(await refine(text), raw: text)
        }
    }

    private func refine(_ transcript: String) async -> RefineOutcome {
        await refineOrFallback(transcript, using: refiner, prompt: mode.prompt, timeout: timeout)
    }
}
