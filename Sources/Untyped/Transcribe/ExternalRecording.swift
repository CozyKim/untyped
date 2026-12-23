import AVFAudio
import Foundation
import Speech
import Synchronization

/// 말소리가 있었는지 알려 줄 인식기. 글자는 판단에만 쓰고 보여주거나 넣지 않는다.
protocol VoiceDetecting: Sendable {
    func begin(inputSequence: AsyncStream<AnalyzerInput>, onPreview: (@Sendable (String) -> Void)?) async throws
    func finish() async throws -> String
}

extension Transcriber: VoiceDetecting {}

/// 녹음하는 동안 들린 말소리. 인식기가 글자를 하나라도 알아들었으면 말소리로 친다 — 소리 크기로는 작은
/// 목소리와 잡음을 가릴 수 없었다. 키보드 소리에서 마침표만 나오는 일이 있어 문장부호는 치지 않는다.
final class VoiceActivity: Sendable {
    private let state = Mutex<(text: String, changes: Int)>(("", 0))

    static func isSpeech(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    func note(_ text: String) {
        guard Self.isSpeech(text) else { return }
        state.withLock {
            guard $0.text != text else { return }
            $0 = (text, $0.changes + 1)
        }
    }

    /// 새 말소리가 들릴 때마다 늘어난다.
    var changes: Int { state.withLock { $0.changes } }
}

/// 새 말소리가 들렸을 때만, 처음부터 지금까지 쌓인 녹음을 외부 STT로 전사해 보여준다.
struct LivePreview: Sendable {
    struct Pace: Sendable {
        /// 요청을 보내는 간격.
        var interval: Duration = .seconds(1)
        var poll: Duration = .milliseconds(100)
    }

    let activity: VoiceActivity
    let speech: any SpeechToText
    let pace: Pace
    let snapshot: @Sendable () async -> Data

    func run(onText: @Sendable (String) -> Void) async {
        var sent = 0
        while !Task.isCancelled {
            let changes = activity.changes
            guard changes > sent else {
                try? await Task.sleep(for: pace.poll)
                continue
            }
            sent = changes
            let startedAt = ContinuousClock.now
            // 실패하면 이번 녹음에서는 그만둔다. 이유는 키를 뗀 뒤의 본 요청이 알린다.
            guard let text = try? await speech.transcribe(wav: snapshot()), !Task.isCancelled else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { onText(trimmed) }
            // 녹음이 길어 요청이 오래 걸리면 그만큼 쉰다. 서버는 끊긴 요청도 끝까지 처리해, 쉬지 않고 보내면
            // 키를 뗀 뒤의 본 요청이 매번 그 뒤에 줄을 선다.
            let took = ContinuousClock.now - startedAt
            try? await Task.sleep(for: max(pace.interval - took, took))
        }
    }
}

/// 외부 STT로 보낼 녹음. 같은 소리를 인식기에도 흘려 말소리가 있었는지 함께 판단한다 — 외부 모델은 무음에서도
/// "네." 같은 말을 지어내, 그대로 넣으면 말하지 않은 글이 전송된다.
actor ExternalRecording {
    private let recorder = AudioRecorder()
    /// nil이면 말소리를 판단하지 않는다.
    private var detector: (any VoiceDetecting)?
    private let activity = VoiceActivity()
    private let pace: LivePreview.Pace
    private var splitter: Task<Void, Never>?
    private var preview: Task<Void, Never>?
    private var previewStopped = false

    init(detector: (any VoiceDetecting)?, pace: LivePreview.Pace = .init()) {
        self.detector = detector
        self.pace = pace
    }

    /// `previewSpeech`가 nil이면 말하는 동안 외부 STT에 아무것도 보내지 않는다.
    func begin(
        inputSequence: AsyncStream<AnalyzerInput>, previewSpeech: (any SpeechToText)?,
        onPreview: @escaping @Sendable (String) -> Void
    ) async {
        let (recorded, recordedInput) = AsyncStream<AnalyzerInput>.makeStream()
        let (heard, heardInput) = AsyncStream<AnalyzerInput>.makeStream()
        splitter = Task {
            for await input in inputSequence {
                recordedInput.yield(input)
                heardInput.yield(input)
            }
            recordedInput.finish()
            heardInput.finish()
        }
        await recorder.begin(inputSequence: recorded)
        let activity = activity
        do {
            try await detector?.begin(inputSequence: heard) { activity.note($0) }
        } catch {
            NSLog("[ExternalRecording] 말소리 감지 시작 실패: %@", String(describing: error))
            detector = nil
        }
        guard detector != nil else {
            // 아무도 읽지 않는 스트림에 녹음이 쌓이지 않게 한다.
            heardInput.finish()
            return
        }
        guard let previewSpeech, !previewStopped else { return }
        let live = LivePreview(activity: activity, speech: previewSpeech, pace: pace) { [recorder] in
            await recorder.snapshot()
        }
        preview = Task { await live.run(onText: onPreview) }
    }

    /// 키를 떼는 즉시 부른다. 마이크를 정리하는 동안 새 요청이 나가면 본 요청이 그 뒤에 줄을 선다.
    /// 준비가 끝나기 전에 불렸으면 미리보기를 시작하지 않는다.
    func stopPreview() {
        previewStopped = true
        preview?.cancel()
        preview = nil
    }

    /// 입력 스트림이 닫힌 뒤 호출한다. 말소리를 판단할 수 없었으면 있었다고 본다 — 감지기 고장으로
    /// 받아쓰기까지 멈추면 안 된다.
    func finish() async -> (wav: Data, hasVoice: Bool) {
        stopPreview()
        await splitter?.value
        let wav = await recorder.finish()
        guard let detector else { return (wav, true) }
        // 이미 들렸으면 확정을 기다리지 않는다.
        if activity.changes > 0 {
            Task { _ = try? await detector.finish() }
            return (wav, true)
        }
        // 짧은 말은 잠정 글자 없이 여기서 처음 나온다.
        guard let text = try? await detector.finish() else { return (wav, true) }
        return (wav, VoiceActivity.isSpeech(text))
    }
}
