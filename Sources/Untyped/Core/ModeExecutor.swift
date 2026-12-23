import Foundation

struct ModeExecution: Sendable {
    enum Result: Equatable, Sendable {
        /// raw가 nil이면 오디오를 한 요청으로 다듬어 원문이 없다.
        case insert(RefineOutcome, raw: String?)
        case command(VoiceCommand, raw: String)
        /// 넣을 것이 없다. raw는 로그에 남길 원문이다. 번역에 실패했을 때만 있고, 원문을 얻기 전에
        /// 실패했으면 nil이다.
        case failed(FallbackReason, raw: String?)
        /// 외부 STT가 실패해 원문부터 없다. 다듬기 서버와 다른 서버라 따로 알린다.
        case transcriptionFailed(FallbackReason)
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

    /// 전사문이 있는 경로. refinesText가 false면 다듬지 않는다. 번역은 이 값과 상관없이 요청한다.
    func run(transcript: String, transcription: Duration, refinesText: Bool) async -> ModeExecution {
        if let command = mode.command(for: transcript) {
            return ModeExecution(
                result: .command(command, raw: transcript), timing: .appleOnly(transcription: transcription)
            )
        }
        guard refinesText || mode.requiresLLM else {
            return ModeExecution(
                result: .insert(.transcribed(transcript), raw: transcript),
                timing: .appleOnly(transcription: transcription)
            )
        }
        let startedAt = ContinuousClock.now
        let result = await refineOrTranslate(transcript)
        return ModeExecution(
            result: result,
            timing: .apple(transcription: transcription, refinement: .now - startedAt)
        )
    }

    /// 외부 STT 경로. 전사한 뒤로는 Apple 전사와 똑같이 처리한다. 실패해도 Apple 전사로 대체하지 않는다 —
    /// 사용자가 고른 모델이 아닌 결과가 말없이 들어가면 안 된다.
    func run(wav: Data, speech: any SpeechToText, speechTimeout: Duration) async -> ModeExecution {
        let startedAt = ContinuousClock.now
        let response = await requestLLMText(timeout: speechTimeout, server: "음성 인식 서버") {
            try await speech.transcribe(wav: wav)
        }
        let transcription = ContinuousClock.now - startedAt
        switch response {
        case .failed(let reason):
            return ModeExecution(
                result: .transcriptionFailed(reason), timing: .appleOnly(transcription: transcription)
            )
        case .text(let text):
            return await run(transcript: text, transcription: transcription, refinesText: true)
        }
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
            return .failed(reason, raw: nil)
        case .text(let text):
            guard mode.needsRawTranscript else { return .insert(.refined(text), raw: nil) }
            if let command = mode.command(for: text) { return .command(command, raw: text) }
            return await refineOrTranslate(text)
        }
    }

    /// 명령이 아닌 전사문을 다듬거나 번역한다. 다듬기는 실패하면 원문을 넣지만 번역은 넣지 않는다 —
    /// 외국어를 기다리는 상대에게 한국어가 들어가면 안 된다.
    private func refineOrTranslate(_ transcript: String) async -> ModeExecution.Result {
        switch mode.task {
        case .dictate, .edit, .rewrite:
            let outcome = await refineOrFallback(transcript, using: refiner, prompt: mode.prompt, timeout: timeout)
            return .insert(outcome, raw: transcript)
        case .translate:
            let response = await requestLLMText(timeout: timeout) {
                try await refiner.refine(transcript, prompt: mode.prompt)
            }
            switch response {
            case .failed(let reason):
                return .failed(reason, raw: transcript)
            case .text(let text):
                guard !TranslationPrompt.isUntranslated(text, source: transcript) else { return .failed(.notTranslated, raw: transcript) }
                return .insert(.refined(text), raw: transcript)
            }
        }
    }
}
