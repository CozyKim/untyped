import AVFAudio
import Foundation
import Speech
import Synchronization
import Testing
@testable import Untyped

/// Apple 인식기 대신 쓴다. 정해 둔 잠정 글자를 시작하자마자 보내고, 끝나면 확정 글자를 돌려준다.
private final class FakeDetector: VoiceDetecting {
    let final: Result<String, RefinerError>
    let failsToBegin: Bool
    private let callback = Mutex<(@Sendable (String) -> Void)?>(nil)
    private let heard = Mutex(0)

    init(final: Result<String, RefinerError> = .success(""), failsToBegin: Bool = false) {
        self.final = final
        self.failsToBegin = failsToBegin
    }

    var bufferCount: Int { heard.withLock { $0 } }
    func hear(_ text: String) { callback.withLock { $0 }?(text) }

    func begin(inputSequence: AsyncStream<AnalyzerInput>, onPreview: (@Sendable (String) -> Void)?) async throws {
        if failsToBegin { throw RefinerError.emptyResponse }
        callback.withLock { $0 = onPreview }
        Task { for await _ in inputSequence { heard.withLock { $0 += 1 } } }
    }

    func finish() async throws -> String { try final.get() }
}

private final class FakeSpeech: SpeechToText {
    private let sizes = Mutex<[Int]>([])
    private let results: Mutex<[Result<String, RefinerError>]>
    let delay: Duration

    /// 요청마다 앞에서부터 하나씩 쓰고, 마지막 결과는 계속 쓴다.
    init(_ results: [Result<String, RefinerError>], delay: Duration = .zero) {
        self.results = Mutex(results)
        self.delay = delay
    }

    var requestCount: Int { sizes.withLock { $0.count } }
    /// 요청마다 보낸 녹음의 샘플 수.
    var sampleCounts: [Int] { sizes.withLock { $0.map { ($0 - 44) / 2 } } }

    func transcribe(wav: Data) async throws -> String {
        sizes.withLock { $0.append(wav.count) }
        try await Task.sleep(for: delay)
        return try results.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }.get()
    }
}

private final class Shown: Sendable {
    private let values = Mutex<[String]>([])
    var texts: [String] { values.withLock { $0 } }
    func add(_ text: String) { values.withLock { $0.append(text) } }
}

private func buffer(_ samples: [Int16]) -> AnalyzerInput {
    let buffer = AVAudioPCMBuffer(pcmFormat: AudioRecorder.format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    for (i, sample) in samples.enumerated() { buffer.int16ChannelData![0][i] = sample }
    return AnalyzerInput(buffer: buffer)
}

/// 샘플을 하나씩 채우지 않는다. 디버그 빌드에서 그 반복이 CPU를 붙들어 시간을 재는 다른 테스트를 방해한다.
private func silence(seconds: Int) -> AnalyzerInput {
    let frames = AVAudioFrameCount(16_000 * seconds)
    let buffer = AVAudioPCMBuffer(pcmFormat: AudioRecorder.format, frameCapacity: frames)!
    buffer.frameLength = frames
    return AnalyzerInput(buffer: buffer)
}

/// 조건이 될 때까지 기다린다. 끝내 안 되면 false.
private func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

private let quick = LivePreview.Pace(interval: .milliseconds(30), poll: .milliseconds(5))

struct ExternalRecordingTests {
    private func start(
        _ detector: FakeDetector?, speech: FakeSpeech? = nil, shown: Shown = Shown()
    ) async -> (ExternalRecording, AsyncStream<AnalyzerInput>.Continuation) {
        let recording = ExternalRecording(detector: detector, pace: quick)
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(buffer([1, 2]))
        await recording.begin(inputSequence: stream, previewSpeech: speech) { shown.add($0) }
        return (recording, continuation)
    }

    // MARK: - 말소리 판단

    @Test func recordingWithoutSpeechIsReportedAsSilent() async {
        let (recording, input) = await start(FakeDetector())
        input.finish()
        let result = await recording.finish()
        #expect(!result.hasVoice)
        #expect(result.wav.count == 44 + 4)
    }

    /// 짧은 말은 잠정 글자 없이 확정 때만 나온다.
    @Test func aWordHeardOnlyAtTheEndCounts() async {
        let (recording, input) = await start(FakeDetector(final: .success("네")))
        input.finish()
        #expect(await recording.finish().hasVoice)
    }

    @Test func speechHeardWhileRecordingCounts() async {
        let detector = FakeDetector()
        let (recording, input) = await start(detector)
        detector.hear("로그")
        input.finish()
        #expect(await recording.finish().hasVoice)
    }

    /// 키보드 소리에서 Apple 인식기가 마침표만 내놓는 일이 있다.
    @Test func punctuationAloneIsNotSpeech() async {
        let detector = FakeDetector(final: .success("."))
        let (recording, input) = await start(detector)
        detector.hear(" .")
        input.finish()
        #expect(await recording.finish().hasVoice == false)
    }

    /// 판단할 수 없으면 막지 않는다. 감지기 고장으로 받아쓰기까지 멈추면 안 된다.
    @Test func withoutAWorkingDetectorTheRecordingIsKept() async {
        for detector in [nil, FakeDetector(failsToBegin: true), FakeDetector(final: .failure(.emptyResponse))] {
            let (recording, input) = await start(detector)
            input.finish()
            let result = await recording.finish()
            #expect(result.hasVoice)
            #expect(result.wav.count == 44 + 4)
        }
    }

    @Test func bothSidesReceiveEveryBuffer() async {
        let detector = FakeDetector()
        let (recording, input) = await start(detector)
        input.yield(buffer([3]))
        input.finish()
        let result = await recording.finish()
        #expect(result.wav[44...] == Data([1, 0, 2, 0, 3, 0]))
        #expect(await eventually { detector.bufferCount == 2 })
    }

    // MARK: - 미리보기

    @Test func nothingIsSentUntilSpeechIsHeard() async throws {
        let detector = FakeDetector(), speech = FakeSpeech([.success("네.")]), shown = Shown()
        let (recording, input) = await start(detector, speech: speech, shown: shown)
        detector.hear(".")
        try await Task.sleep(for: .milliseconds(150))
        #expect(speech.requestCount == 0)
        #expect(shown.texts == [])
        input.finish()
        _ = await recording.finish()
    }

    @Test func eachNewSpeechIsSentOnceAndTheExternalTextIsShown() async throws {
        let detector = FakeDetector(), speech = FakeSpeech([.success(" 한번 "), .success("한번 확인해")]), shown = Shown()
        let (recording, input) = await start(detector, speech: speech, shown: shown)
        detector.hear("1번")
        #expect(await eventually { shown.texts == ["한번"] })
        // 새 말소리가 없으면 시간이 지나도, 같은 글자가 다시 와도 보내지 않는다.
        detector.hear("1번")
        try await Task.sleep(for: .milliseconds(150))
        #expect(speech.requestCount == 1)
        detector.hear("1번 확인해")
        #expect(await eventually { shown.texts == ["한번", "한번 확인해"] })
        #expect(speech.requestCount == 2)
        input.finish()
        _ = await recording.finish()
    }

    /// 앞부분을 잘라 보내면 문맥을 잃고, 화면의 글자가 키를 뗀 뒤의 결과와 달라진다.
    @Test func everyPreviewSendsTheWholeRecordingFromTheStart() async throws {
        let detector = FakeDetector(), speech = FakeSpeech([.success("로그")])
        let (recording, input) = await start(detector, speech: speech)
        #expect(await eventually { detector.bufferCount == 1 })
        detector.hear("로그")
        #expect(await eventually { speech.requestCount == 1 })
        input.yield(silence(seconds: 30))
        input.yield(silence(seconds: 30))
        #expect(await eventually { detector.bufferCount == 3 })
        detector.hear("로그 확인")
        #expect(await eventually { speech.requestCount == 2 })
        #expect(speech.sampleCounts == [2, 2 + 16_000 * 60])
        input.finish()
        #expect(await recording.finish().wav.count == 44 + (2 + 16_000 * 60) * 2)
    }

    /// 서버가 꺼졌거나 키가 틀렸으면 1초마다 다시 두드리지 않는다. 이유는 키를 뗀 뒤 본 요청이 알린다.
    @Test func aFailedPreviewIsNotRetried() async throws {
        let detector = FakeDetector(final: .success("로그")), speech = FakeSpeech([.failure(.badStatus(401))]), shown = Shown()
        let (recording, input) = await start(detector, speech: speech, shown: shown)
        detector.hear("로그")
        #expect(await eventually { speech.requestCount == 1 })
        detector.hear("로그 확인")
        try await Task.sleep(for: .milliseconds(150))
        #expect(speech.requestCount == 1)
        input.finish()
        #expect(await recording.finish().hasVoice)
    }

    @Test func aPreviewStillInFlightIsDroppedWhenRecordingEnds() async throws {
        let detector = FakeDetector(), speech = FakeSpeech([.success("늦은 글자")], delay: .milliseconds(200)), shown = Shown()
        let (recording, input) = await start(detector, speech: speech, shown: shown)
        detector.hear("로그")
        #expect(await eventually { speech.requestCount == 1 })
        input.finish()
        let startedAt = ContinuousClock.now
        _ = await recording.finish()
        #expect(ContinuousClock.now - startedAt < .milliseconds(150))
        try await Task.sleep(for: .milliseconds(300))
        #expect(shown.texts == [])
    }

    /// 키를 뗀 뒤 마이크를 멈추고 소리를 되돌리는 동안에도 인식기는 마지막 말을 뒤늦게 알려 온다. 그때 요청이
    /// 새로 나가면 본 요청이 그 뒤에 줄을 선다.
    @Test func speechReportedAfterKeyUpSendsNothing() async throws {
        let detector = FakeDetector(), speech = FakeSpeech([.success("로그")]), shown = Shown()
        let (recording, input) = await start(detector, speech: speech, shown: shown)
        await recording.stopPreview()
        detector.hear("로그 확인")
        try await Task.sleep(for: .milliseconds(150))
        #expect(speech.requestCount == 0)
        input.finish()
        #expect(await recording.finish().hasVoice)
    }

    /// 짧게 눌렀다 떼면 준비가 끝나기 전에 키가 올라온다.
    @Test func aPreviewStoppedBeforeSetupNeverStarts() async throws {
        let detector = FakeDetector(), speech = FakeSpeech([.success("로그")])
        let recording = ExternalRecording(detector: detector, pace: quick)
        await recording.stopPreview()
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        await recording.begin(inputSequence: stream, previewSpeech: speech) { _ in }
        detector.hear("로그")
        try await Task.sleep(for: .milliseconds(150))
        #expect(speech.requestCount == 0)
        input.finish()
        _ = await recording.finish()
    }

    @Test func previewCanBeTurnedOffWhileTheGateStays() async throws {
        let detector = FakeDetector()
        let (recording, input) = await start(detector, speech: nil)
        input.finish()
        #expect(await recording.finish().hasVoice == false)
    }
}

/// 실제 Apple 인식기로 확인한다. 외부 모델은 무음에서도 "네."를 지어내므로 이 판단이 막아야 한다.
@Test func appleRecognizerReportsSilenceAsNoSpeech() async throws {
    try #require(await Transcriber.accepts(AudioRecorder.format))
    let recording = ExternalRecording(detector: Transcriber())
    let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
    continuation.yield(buffer([Int16](repeating: 0, count: 16_000)))
    await recording.begin(inputSequence: stream, previewSpeech: nil) { _ in }
    continuation.finish()
    #expect(await recording.finish().hasVoice == false)
}
