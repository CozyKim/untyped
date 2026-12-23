import AVFAudio
import AppKit
import Foundation
import Observation

/// 상태 기계와 실제 컴포넌트를 잇는 유일한 지점.
/// 하위 모듈들은 서로를 모른다.
@MainActor
@Observable
final class Coordinator {
    private(set) var state: DictationState = .idle
    private(set) var level: Float = 0
    /// 다듬기 서버에 연결할 수 있는지. 메뉴가 이 값을 보고 안내 문구를 보여준다.
    /// 다듬기가 실패해도 원본 전사로 자동 대체되므로, 이 값은 받아쓰기 동작
    /// 자체를 막지 않고 상태를 알려주는 용도로만 쓴다.
    private(set) var refinerAvailable = true
    /// 현재 적용된 설정. 설정 창이 초안의 출발점으로 읽고, 메뉴가 단축키 이름을 보여준다.
    private(set) var config: AppConfig

    private let overlay = OverlayController()
    private var refiner: any TextRefiner
    /// 오디오를 한 요청으로 다듬는 쪽. 텍스트 다듬기와 같은 서버 클라이언트다.
    private var audioRefiner: any AudioRefiner
    private var hotkeyMonitors: [RecordingRoute: HotkeyMonitor] = [:]
    private var installedShortcuts: [RecordingRoute: KeyboardShortcut] = [:]
    private var started = false
    private var hotkeyRefreshPending = false
    private(set) var shortcutCaptureActive = false
    private var availabilityPoll: Task<Void, Never>?
    /// 설정이 켜져 있으면 주기적으로 모델을 건드려 서버의 유휴 TTL을 새로 시작한다.
    private let keepAlive = KeepAlive()
    private var capture: AudioCapture?
    /// 녹음을 받는 쪽. 설정의 전사 방식에 따라 셋 중 하나만 있다.
    private var transcriber: Transcriber?
    private var recorder: AudioRecorder?
    private var externalRecording: ExternalRecording?
    private let escape = EscapeMonitor()
    /// 이번 녹음이 시작될 때의 전사 방식. Apple 두 경로(다듬기 있음·없음)는 싱크가 같아 어느 싱크가
    /// 살아 있는지만으로는 가릴 수 없고, 녹음 중에 설정이 바뀌어도 이 녹음은 시작한 쪽을 따라야 한다.
    private var captureBackend: TranscriptionBackend = .apple
    /// 이번 녹음을 시작할 때의 프롬프트·앱별 말투·명령 규칙과 그것으로 정한 처리 방식. 녹음 중 저장한 프롬프트와
    /// 규칙은 다음 녹음부터 적용된다. 서버·모델·제한 시간·Return은 여기 없고 녹음을 마친 뒤 config에서 읽는다.
    private var captureSettings: ModeSettings
    private var captureMode: RecordingMode
    /// 이번 녹음을 시작할 때 키보드를 쥔 앱. 떠 있는 패널에서 시작했으면 그 패널에만 넣는다.
    private var captureRecipient: KeyboardRecipient?
    private var commandInput: VoiceCommandInput?
    private var commandOrigin: NSRunningApplication?
    private var commandOriginHasFocus: (() -> Bool)?
    private var commandTarget: NSRunningApplication?
    private let muter = SystemAudioMuter()
    /// beginCapture()를 감싼 핸들. 짧게 눌렀다 떼면 setup이 끝나기 전에
    /// finishAndInsert()가 먼저 시작될 수 있어, 그 가드가 "설정 실패"가 아니라
    /// "아직 안 끝남"을 보고 오판하지 않도록 이 핸들을 먼저 기다리게 한다.
    private var captureSetup: Task<Void, Never>?
    /// 녹음 세션 번호. 미리보기 콜백이 자기 번호를 들고 있어, 다음 녹음이 시작된 뒤 도착한 이전 녹음의
    /// 중간 결과를 걸러 낸다.
    private var captureSession = 0
    /// 이번 녹음의 예열 요청 시각. 다듬기가 시간 초과됐을 때 콜드 스타트(모델 로드) 때문이었는지
    /// 로그에 적기 위해 시작과 완료를 기억한다.
    private var warmUpStartedAt: ContinuousClock.Instant?
    private var warmUpFinishedAt: ContinuousClock.Instant?
    /// 서버가 모델이 올라와 있다고 답해 이번 녹음에는 예열 요청을 보내지 않았다.
    private var warmUpSkipped = false
    /// 직전 로그 쓰기. 다음 쓰기가 이걸 기다려 파일에 순서대로 붙는다.
    private var logWrite: Task<Void, Never>?

    init(config: AppConfig) {
        self.config = config
        let settings = ModeSettings(config)
        self.captureSettings = settings
        self.captureMode = ModeResolver.resolve(
            context: RecordingContext(route: .frontmost, frontmostAppID: nil, targetAppID: nil), settings: settings
        )
        let client = Self.makeClient(config)
        self.refiner = client
        self.audioRefiner = client
    }

    func start() {
        guard !started else { return }
        started = true
        escape.onCancel = { [weak self] in self?.cancelCapture() }
        rebuildHotkeys()
        restartAvailabilityPoll()
        restartKeepAlive()
    }

    /// 녹음 중에는 기존 키의 뗌을 유지하고 완료 후 새 단축키를 설치한다.
    func apply(_ newConfig: AppConfig) {
        let previous = config
        config = newConfig
        let client = Self.makeClient(newConfig)
        refiner = client
        audioRefiner = client
        if started, previous.recordingShortcuts != newConfig.recordingShortcuts || hotkeyMonitors.values.contains(where: { !$0.isInstalled }) {
            if state == .idle { rebuildHotkeys() }
            else { hotkeyRefreshPending = true }
        }
        restartAvailabilityPoll()
        restartKeepAlive()
    }

    private func rebuildHotkeys() {
        guard !shortcutCaptureActive else { hotkeyRefreshPending = true; return }
        for monitor in hotkeyMonitors.values { monitor.stop() }
        hotkeyMonitors.removeAll()
        installedShortcuts = config.recordingShortcuts
        for (route, key) in installedShortcuts {
            let monitor = HotkeyMonitor(key: key, onFailure: { [weak self] message in
                self?.overlay.showNotice(message)
            }) { [weak self] event in
                self?.handle(event, from: route)
            }
            hotkeyMonitors[route] = monitor
            monitor.start()
        }
        hotkeyRefreshPending = false
    }

    func beginShortcutCapture() -> Bool {
        guard state == .idle, !shortcutCaptureActive else { return false }
        shortcutCaptureActive = true
        for monitor in hotkeyMonitors.values { monitor.stop() }
        return true
    }

    func endShortcutCapture() {
        guard shortcutCaptureActive else { return }
        shortcutCaptureActive = false
        if started { rebuildHotkeys() }
    }

    /// 다듬기 백엔드는 OpenAI 호환 서버 하나뿐이다. 설정으로 주소·모델·키만 갈아끼운다.
    /// 같은 서버가 오디오를 한 요청으로 다듬는 일도 맡는다.
    private static func makeClient(_ config: AppConfig) -> OpenAICompatibleRefiner {
        OpenAICompatibleRefiner(
            baseURL: config.baseURL, model: config.model, apiKey: config.apiKeyOrNil,
            maxTokens: config.maxTokens
        )
    }

    private func restartAvailabilityPoll() {
        availabilityPoll?.cancel()
        availabilityPoll = Task { await pollRefinerAvailability() }
    }

    private func pollRefinerAvailability() async {
        while !Task.isCancelled {
            let available = await refiner.isAvailable
            // 취소된 뒤 돌아온 결과는 이전 서버의 것이다. 새 폴링이 쓰게 둔다.
            guard !Task.isCancelled else { return }
            refinerAvailable = available
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// 설정이 바뀌면 새 서버·간격으로 다시 시작한다. 진행 중이던 요청은 취소된다. 꺼져 있으면 멈추기만
    /// 한다. 받아쓰기가 진행 중인 주기는 건너뛴다 — 그 다듬기 요청이 모델을 건드리고, 끼어든 요청은
    /// 다듬기 응답만 늦춘다.
    private func restartKeepAlive() {
        let refiner = refiner
        let prompt = config.dictationPrompt
        keepAlive.start(
            every: config.keepAlivePeriod,
            isBusy: { [weak self] in self?.state != .idle },
            touch: { try await refiner.keepAlive(prompt: prompt) }
        )
    }

    private func handle(_ event: TriggerEvent, from route: RecordingRoute) {
        guard !shortcutCaptureActive else { return }
        let destination = route.destination
        let promoting: Bool
        if case .holding(_, let active) = state, let incoming = installedShortcuts[route], let previous = installedShortcuts[active] {
            promoting = incoming.canPromote(from: previous)
        } else { promoting = false }
        var rejectedPromotion: String?
        // 앱으로 보내기는 대상 앱이 실행 중일 때만 시작한다. 말하기 전에 알려야 헛수고가
        // 없으므로 녹음 시작 시점에 확인하고, reduce에 넘기지 않아 상태는 idle로 남긴다.
        if destination == .targetApp, state == .idle || promoting, case .keyDown = event {
            if config.targetAppBundleID.flatMap({ TargetApp.runningApplication(bundleID: $0) }) == nil {
                let notice = "\(targetAppName) 앱이 실행 중이 아님"
                if promoting { rejectedPromotion = notice }
                else { overlay.showNotice(notice); return }
            }
        }
        // 토글을 끄면 "짧은 누름"이 성립하지 않아 keyUp이 항상 처리로 넘어간다 — push-to-talk.
        let threshold: Duration = config.toggleEnabled ? DictationTuning.holdThreshold : .zero
        let (next, effect) = reduce(
            state, event, from: route, now: .now, threshold: threshold,
            promoting: promoting, promotionAllowed: rejectedPromotion == nil
        )
        state = next
        switch effect {
        case .startCapture:
            captureSettings = ModeSettings(config)
            configureCaptureIntent(route)
            overlay.show(status: .listening(mode: captureMode.label))
            escape.start()
            // 키를 누르는 순간 다듬기 서버를 깨운다. 말하는 동안 모델 로드와 프리픽스
            // 캐시가 끝나 있어야 전사 직후 바로 다듬을 수 있다. 결과는 기다리지 않는다.
            // 서버가 모델이 이미 올라와 있다고 답하면(oMLX /health) 1토큰 요청도 보내지 않는다 —
            // 녹음 시작과 겹치는 부하를 줄인다. 확인이 안 되는 서버는 지금까지처럼 예열한다.
            // 예열을 꺼 두면 health 확인도 하지 않는다 — 그 결과로 정하는 일이 예열뿐이다.
            // STT만 쓰는 경로의 받아쓰기는 LLM에 아무것도 묻지 않으므로 예열도 없다. 수정과 번역은 그 경로에서도
            // 서버가 필요하므로 예열한다.
            // 상태는 매번 비워 이전 녹음의 예열 시각이 이번 로그에 섞이지 않게 한다.
            warmUpStartedAt = nil
            warmUpFinishedAt = nil
            warmUpSkipped = false
            if config.warmUpEnabled, config.transcriptionBackend.refinesText || captureMode.requiresLLM {
                let refiner = refiner
                let prompt = captureMode.prompt
                let startedAt = ContinuousClock.now
                warmUpStartedAt = startedAt
                Task { [weak self] in
                    let needsWarmUp = await refiner.health.needsWarmUp
                    if needsWarmUp {
                        await refiner.warmUp(prompt: prompt)
                    }
                    // 다음 녹음이 이미 시작됐으면 그쪽 예열이 기준이므로 덮어쓰지 않는다.
                    guard let self, self.warmUpStartedAt == startedAt else { return }
                    self.warmUpSkipped = !needsWarmUp
                    self.warmUpFinishedAt = .now
                }
            }
            captureSession += 1
            captureSetup = Task { await beginCapture() }
        case .changeCaptureIntent:
            let previousLabel = captureMode.label
            configureCaptureIntent(route)
            // 이름이 같은데도 다시 띄우면 파형과 미리보기만 초기화된다.
            if captureMode.label != previousLabel {
                overlay.show(status: .listening(mode: captureMode.label))
            }
        case .discardCapture:
            discardCapture(notice: rejectedPromotion ?? "녹음 취소됨")
        case .stopCaptureAndProcess(let route):
            escape.stop()
            overlay.show(status: .refining)
            Task { await finishAndInsert(destination: route.destination) }
        case .none:
            break
        }
    }

    private func cancelCapture() {
        let (next, effect) = cancelRecording(state)
        guard effect == .discardCapture else { return }
        state = next
        discardCapture(notice: "녹음 취소됨")
    }

    private func discardCapture(notice: String) {
        escape.stop()
        let session = captureSession
        Task { await discardProvisionalCapture(session: session, notice: notice) }
    }

    private func discardProvisionalCapture(session: Int, notice: String) async {
        guard captureSession == session else { return }
        await externalRecording?.stopPreview()
        await captureSetup?.value
        guard captureSession == session else { return }
        await capture?.stop()
        await muter.unmute()
        if let transcriber { _ = try? await transcriber.finish() }
        if let recorder { _ = await recorder.finish() }
        if let externalRecording { _ = await externalRecording.finish() }
        guard captureSession == session else { return }
        reset()
        overlay.showNotice(notice)
    }

    /// 키를 이어받을 때도 부른다. 그때는 captureSettings를 새로 찍지 않아 처음 녹음의 설정을 유지한다.
    private func configureCaptureIntent(_ route: RecordingRoute) {
        captureRecipient = KeyboardRecipient.current()
        // AI 수정은 선택한 글이 있는지에 따라 할 일이 달라지므로 입력창을 먼저 읽는다.
        let editInput = route == .edit ? VoiceCommandInput.capture(readsSelection: true) : nil
        let context = RecordingContext(
            route: route, frontmostAppID: captureRecipient?.bundleID,
            targetAppID: config.targetAppBundleID, hasSelection: editInput?.selection != nil
        )
        captureMode = ModeResolver.resolve(context: context, settings: captureSettings)
        commandInput = nil
        commandOrigin = nil
        commandOriginHasFocus = nil
        commandTarget = nil
        if captureMode.acceptsCommands {
            commandOrigin = NSWorkspace.shared.frontmostApplication
            let originInput = route == .edit ? editInput : VoiceCommandInput.capture()
            commandOriginHasFocus = originInput?.isCurrent ?? VoiceCommandInput.captureFocus()
            if route.destination == .targetApp {
                commandTarget = config.targetAppBundleID.flatMap { TargetApp.runningApplication(bundleID: $0) }
                commandInput = commandTarget.flatMap { VoiceCommandInput.capture(pid: $0.processIdentifier) }
            } else { commandInput = originInput }
        }
    }

    /// 알림 문구용. 설정에 앱이 없으면 "대상"으로 대체해 문장이 깨지지 않게 한다.
    private var targetAppName: String {
        config.targetAppBundleID.map(TargetApp.displayName(bundleID:)) ?? "대상"
    }

    private func beginCapture() async {
        let session = captureSession
        // 음소거 대상 고르기는 프로세스마다 coreaudiod에 물어 40ms 넘게 걸린다. 마이크 준비와
        // 겹쳐 돌려 음소거가 걸리는 시점을 늦추지 않는다.
        async let renderers = muter.tapRenderers()
        do {
            // 백엔드는 녹음 시작 시점의 설정을 따른다. 녹음 중에 바뀌어도 이 녹음은 시작한
            // 쪽이 받는다 — finishAndInsert()는 어느 싱크가 살아 있는지와 이 스냅샷으로 판단한다.
            let backend = config.transcriptionBackend
            captureBackend = backend
            let format: AVAudioFormat
            switch backend {
            case .apple, .appleOnly: format = try await Transcriber.targetAudioFormat()
            case .llmAudio, .externalSTT: format = AudioRecorder.format
            }
            let newCapture = AudioCapture(targetFormat: format) { [weak self] value in
                Task { @MainActor in
                    self?.level = value
                    self?.overlay.update(level: value)
                }
            }
            let stream = try await newCapture.start()
            switch backend {
            case .apple, .appleOnly:
                let newTranscriber = Transcriber()
                try await newTranscriber.begin(inputSequence: stream) { [weak self] text in
                    Task { @MainActor in self?.showPreview(text, from: session) }
                }
                transcriber = newTranscriber
            case .llmAudio:
                // 이 경로에는 미리보기가 없다 — 녹음을 마친 뒤 통째로 보내 중간 결과가 없다.
                let newRecorder = AudioRecorder()
                await newRecorder.begin(inputSequence: stream)
                recorder = newRecorder
            case .externalSTT:
                let recording = ExternalRecording(
                    detector: await Transcriber.accepts(AudioRecorder.format) ? Transcriber() : nil
                )
                let speech = config.speechPreviewEnabled ? ExternalTranscriber(server: config.speechServer) : nil
                // 준비하는 사이 키를 떼도 미리보기를 멈출 수 있게 먼저 둔다.
                externalRecording = recording
                await recording.begin(
                    inputSequence: stream, previewSpeech: state.isListening ? speech : nil
                ) { [weak self] text in
                    Task { @MainActor in self?.showPreview(text, from: session) }
                }
            }
            capture = newCapture
            // 마이크와 분석기가 먼저 돌기 시작한 뒤에 음소거한다. 탭과 aggregate device를
            // 만드는 데 100~200ms가 걸려, 먼저 하면 그만큼 첫 음절을 놓친다.
            // 여기까지 오는 데 150ms 이상 걸리므로 짧게 눌렀다 떼면 이미 키가 올라와 있다.
            // 그때 걸면 finishAndInsert()가 곧 풀긴 해도 뗀 뒤 200~500ms 동안 소리가 끊겼다
            // 돌아오는 게 들리고, 녹음은 끝났으니 막을 되울림도 없다.
            if state.isListening {
                await muter.mute(renderers: await renderers)
            }
        } catch {
            NSLog("[Coordinator] 녹음 시작 실패: %@", String(describing: error))
            reset()
        }
    }

    /// 미리보기 분석기가 보낸 잠정 전사. 지금 녹음의 것이고 아직 듣는 중일 때만 오버레이에 올린다.
    /// 삽입·로그와는 무관하다 — 그쪽은 finish()가 돌려주는 확정 전사만 쓴다.
    private func showPreview(_ text: String, from session: Int) {
        guard acceptsPreview(from: session, current: captureSession, state: state) else { return }
        overlay.update(preview: text)
    }

    private func finishAndInsert(destination: InsertDestination) async {
        // reset() 뒤 원인 확인을 기다리는 동안 다음 녹음이 captureMode를 바꿀 수 있어 먼저 잡아 둔다.
        let mode = captureMode
        await externalRecording?.stopPreview()
        // 짧게 눌렀다 떼면 beginCapture()의 네 번의 await(포맷 조회, 마이크 시작,
        // 분석기 시작, 음소거)가 아직 안 끝난 채로 여기 먼저 도착할 수 있다. 기다리지
        // 않으면 아래 가드가 capture/transcriber를 nil로 보고 "설정 실패"로
        // 오판해 즉시 idle로 돌아가는데, beginCapture()는 뒤늦게 계속 진행되어
        // 아무도 멈추지 않는 마이크와 SpeechAnalyzer를 남긴다.
        await captureSetup?.value
        guard let capture else { reset(); return }
        let recorded = await capture.recordedDuration
        await capture.stop()
        // 다듬는 동안에는 소리가 돌아와 있어야 하므로 삽입까지 기다리지 않는다.
        await muter.unmute()

        // 삽입 중에 설정이 교체돼도 로그는 실제로 다듬기를 시도한 서버를 가리켜야 한다.
        let refiner = refiner
        let baseURL = config.baseURL
        let speechServer = config.speechServer
        let base: Duration = .seconds(config.refineTimeoutSeconds)
        // 오디오를 듣고 써내는 일이라 LLM 오디오와 같은 만큼 기다린다. 시간이 지나면 넣을 원본이 없다.
        let speechTimeout = audioRefineTimeout(for: recorded, base: base)
        let timeout: Duration
        let execution: ModeExecution
        if let transcriber {
            let startedAt = ContinuousClock.now
            let text = (try? await transcriber.finish()) ?? ""
            let transcription = ContinuousClock.now - startedAt
            // 빈 문자열이면 아무 동작도 하지 않는다. 빈 붙여넣기를 막는다.
            guard !text.isEmpty else { reset(); return }
            timeout = refineTimeout(for: recorded, base: base)
            execution = await ModeExecutor(
                mode: mode, refiner: refiner, audioRefiner: audioRefiner, timeout: timeout
            ).run(transcript: text, transcription: transcription, refinesText: captureBackend.refinesText)
        } else if let recorder {
            let wav = await recorder.finish()
            guard !wav.isEmpty else { reset(); return }
            timeout = audioRefineTimeout(for: recorded, base: base)
            execution = await ModeExecutor(
                mode: mode, refiner: refiner, audioRefiner: audioRefiner, timeout: timeout
            ).run(wav: wav)
        } else if let externalRecording {
            let (wav, hasVoice) = await externalRecording.finish()
            guard !wav.isEmpty else { reset(); return }
            // 외부 모델은 무음에서도 말을 지어내므로 보내지 않는다.
            guard hasVoice else {
                reset()
                overlay.showNotice("말소리 없음 — 삽입 안 함")
                if config.logEnabled, let url = DictationLog.fileURL {
                    appendLog(DictationLog.failureEntry(
                        label: "말소리 없음", recorded: recorded, at: Date(), mode: mode.label
                    ), to: url)
                }
                return
            }
            timeout = refineTimeout(for: recorded, base: base)
            execution = await ModeExecutor(
                mode: mode, refiner: refiner, audioRefiner: audioRefiner, timeout: timeout
            ).run(wav: wav, speech: ExternalTranscriber(server: speechServer), speechTimeout: speechTimeout)
        } else {
            reset()
            return
        }
        // 예열 상태는 모드 실행이 끝난 직후에 읽는다. 로그는 삽입 뒤에 쓰는데 그때는 다음 녹음이
        // 시작돼 예열 시각이 덮여 있을 수 있다.
        let warmUp = warmUpState(now: .now)
        let loggedAt = Date()

        switch execution.result {
        case .command(let command, let raw):
            // 받아쓰기 키로 말한 명령에는 말투가 쓰이지 않는다.
            let label: String? = if case .dictate = mode.task { nil } else { mode.label }
            await finishVoiceCommand(
                command, raw: raw, destination: destination, recorded: recorded,
                timeout: timeout, timing: execution.timing, mode: label
            )
        case .failed(let reason, let raw):
            let label = if case .translate = mode.task { reason.label(for: "번역") } else { reason.label }
            reset()
            overlay.showNotice("\(label) — 삽입 안 함")
            if config.logEnabled, let url = DictationLog.fileURL {
                let cause = await fallbackCause(
                    for: reason, timeout: timeout, warmUp: warmUp, refiner: refiner, baseURL: baseURL
                )
                let entry = DictationLog.failureEntry(
                    label: label, recorded: recorded, at: loggedAt, cause: cause, timing: execution.timing,
                    raw: raw, mode: mode.label
                )
                appendLog(entry, to: url)
            }
        case .transcriptionFailed(let reason):
            let label = reason.label(for: "음성 인식")
            reset()
            overlay.showNotice("\(label) — 삽입 안 함")
            if config.logEnabled, let url = DictationLog.fileURL {
                let entry = DictationLog.failureEntry(
                    label: label, recorded: recorded, at: loggedAt,
                    cause: transcriptionCause(reason: reason, timeout: speechTimeout, server: speechServer),
                    timing: execution.timing, mode: mode.label
                )
                appendLog(entry, to: url)
            }
        case .insert(let outcome, let raw):
            let pressReturn = mode.permitsAutomaticReturn
                && config.pressesReturn(for: destination, outcome: outcome)
            let insertionTarget = destination == .targetApp ? targetAppName : "현재 앱"
            let delivery = await deliver(outcome.text, to: destination, pressReturn: pressReturn)
            reset()
            // 삽입 자체가 안 됐으면 그 사실이 폴백 이유보다 먼저다.
            if let failure = delivery.failure {
                overlay.showNotice(failure)
            } else if case .fallback(_, let reason) = outcome {
                overlay.showNotice("\(reason.label) — 원본 삽입")
            }
            if config.logEnabled, let url = DictationLog.fileURL {
                var cause: String?
                if case .fallback(_, let reason) = outcome {
                    cause = await fallbackCause(
                        for: reason, timeout: timeout, warmUp: warmUp, refiner: refiner, baseURL: baseURL
                    )
                }
                let entry = DictationLog.entry(
                    raw: raw, outcome: outcome, recorded: recorded, at: loggedAt, cause: cause,
                    timing: execution.timing, insertion: "\(insertionTarget) · \(delivery.diagnostic)",
                    environment: delivery.environment, mode: mode.label
                )
                appendLog(entry, to: url)
            }
        }
    }

    /// 결과를 입력창에 넣는다. failure는 사용자에게 알릴 문구로 넣었으면 nil이고, diagnostic과 environment는
    /// 로그용이다. environment는 포커스를 확인할 수 없었으면 nil이다.
    private func deliver(
        _ text: String, to destination: InsertDestination, pressReturn: Bool
    ) async -> (failure: String?, diagnostic: String, environment: String?) {
        var failure: String?
        var diagnostic = ""
        var environment: String?
        switch destination {
        case .frontmost:
            let result = await TextInserter.insert(
                text, pressReturn: pressReturn, startedWith: captureRecipient,
                onDiagnostic: { diagnostic = $0 }, onEnvironment: { environment = $0 }
            )
            if result != .posted {
                failure = "전송을 완료하지 못함 — 입력창과 클립보드를 확인하세요"
            }
        case .targetApp:
            // 녹음 중에 설정이 바뀌어 대상 앱이 비었으면 실행 중이 아닌 것과 같이 다룬다.
            let result: TargetApp.SendResult
            if let bundleID = config.targetAppBundleID {
                result = await TargetApp.send(
                    text, toAppWithBundleID: bundleID, pressReturn: pressReturn,
                    onDiagnostic: { diagnostic = $0 }, onEnvironment: { environment = $0 }
                )
            } else {
                result = .notRunning
                diagnostic = "게시 전 중단 · 대상 앱이 설정되지 않음"
            }
            if result == .failed {
                failure = "\(targetAppName) 전송을 완료하지 못함 — 입력창과 클립보드를 확인하세요"
            } else if result != .posted {
                failure = "\(targetAppName) 앱에 넣을 수 없음 — 삽입 안 함"
            }
        }
        return (failure, diagnostic, environment)
    }

    /// 명령에는 일반 받아쓰기의 삽입/자동 Return 경로를 사용하지 않는다.
    private func finishVoiceCommand(
        _ command: VoiceCommand, raw: String, destination: InsertDestination,
        recorded: Duration, timeout: Duration, timing: DictationTiming, mode: String?
    ) async {
        let input = commandInput
        let origin = commandOrigin
        let originHasFocus = commandOriginHasFocus
        let target = commandTarget
        let client = Self.makeClient(config)
        let shouldLog = config.logEnabled
        let startedAt = ContinuousClock.now
        var preparationFailure: String?
        if destination == .targetApp, let target, input != nil {
            // 녹음 중 사용자가 이동한 다른 입력창의 포커스를 빼앗지 않는다.
            let prepared = await VoiceCommandProcessor.prepareTarget(originIsCurrent: originHasFocus) {
                guard !target.isTerminated else { return false }
                if target != origin { _ = target.activate(options: []) }
                return await TargetApp.waitUntilKeyboardFocus(target)
            }
            if !prepared { preparationFailure = "입력창 포커스 확인 실패 — 명령 중단" }
        }
        let result: VoiceCommandProcessor.Outcome
        if let preparationFailure {
            result = .failed(preparationFailure)
        } else {
            result = await VoiceCommandProcessor.run(command, input: input) { text, instruction in
                await requestLLMText(timeout: timeout) {
                    try await client.edit(text, instruction: instruction)
                }
            } rewrite: { selection, instruction in
                await requestLLMText(timeout: rewriteTimeout(base: timeout, selectedLength: selection.selected.count)) {
                    try await client.rewrite(selection, instruction: instruction)
                }
            }
        }
        let commandDuration = ContinuousClock.now - startedAt
        let completeTiming: DictationTiming
        switch timing {
        case .appleOnly(let transcription):
            completeTiming = .apple(transcription: transcription, refinement: commandDuration)
        case .apple(let transcription, let refinement):
            completeTiming = .apple(transcription: transcription, refinement: refinement + commandDuration)
        case .llmAudio(let request):
            completeTiming = .llmAudio(request: request + commandDuration)
        }
        // 명령이 성공했고 대상 입력창에 포커스가 남아 있을 때만 원래 앱으로 돌아간다.
        if destination == .targetApp, let target, let origin, target != origin,
           !origin.isTerminated, input?.isCurrent() == true {
            switch result {
            case .edited, .submitted:
                if case .submitted = result { try? await Task.sleep(for: .milliseconds(200)) }
                if input?.isCurrent() == true { _ = origin.activate(options: []) }
            case .failed: break
            }
        }
        let loggedAt = Date()
        var environment: String?
        if shouldLog, case .failed = result { environment = FocusReading.currentLine() }
        reset()
        overlay.showNotice(result.notice)
        if shouldLog, let url = DictationLog.fileURL {
            let entry: String
            switch result {
            case .edited(let text):
                entry = DictationLog.entry(
                    raw: raw, outcome: .refined(text), recorded: recorded, at: loggedAt,
                    timing: completeTiming, insertion: "음성 수정 · \(result.notice)", mode: mode
                )
            case .submitted:
                entry = DictationLog.entry(
                    raw: raw, outcome: .transcribed("Enter"), recorded: recorded, at: loggedAt,
                    timing: completeTiming, insertion: "음성 보내기 · \(result.notice)", mode: mode
                )
            case .failed(let reason):
                entry = DictationLog.failureEntry(
                    label: "음성 명령 중단", recorded: recorded, at: loggedAt,
                    cause: reason, timing: completeTiming, environment: environment, mode: mode
                )
            }
            appendLog(entry, to: url)
        }
    }

    /// 파일 쓰기는 삽입이 끝난 뒤의 부수 작업이라 메인 액터를 붙들지 않는다. 다만 연결
    /// 확인이 최대 2초라 다음 받아쓰기의 로그가 먼저 도착할 수 있으므로, 직전 쓰기를
    /// 기다려 순서를 지킨다 — FileHandle의 seek+write는 두 작업이 겹치면 서로 덮어쓴다.
    private func appendLog(_ entry: String, to url: URL) {
        let previous = logWrite
        logWrite = Task.detached {
            await previous?.value
            do {
                try DictationLog.append(entry, to: url)
            } catch {
                NSLog("[Coordinator] 로그 기록 실패: %@", String(describing: error))
            }
        }
    }

    private func warmUpState(now: ContinuousClock.Instant) -> WarmUpState {
        guard let startedAt = warmUpStartedAt else { return .notStarted }
        guard let finishedAt = warmUpFinishedAt else { return .running(for: now - startedAt) }
        return warmUpSkipped ? .skipped : .finished(in: finishedAt - startedAt)
    }

    /// 폴백이나 오디오 다듬기 실패일 때 로그에 적을 원인을 판정한다. 로컬 LLM 서버 연결
    /// 확인(최대 2초)은 삽입과 상태 초기화가 끝난 뒤에 하므로 사용자를 기다리게 하지 않는다.
    private func fallbackCause(
        for reason: FallbackReason, timeout: Duration, warmUp: WarmUpState,
        refiner: any TextRefiner, baseURL: URL
    ) async -> String? {
        switch reason {
        case .timeout, .failed:
            let reachable = await refiner.isAvailable
            return Untyped.fallbackCause(
                reason: reason, timeout: timeout, serverReachable: reachable,
                warmUp: warmUp, baseURL: baseURL
            )
        case .noRefiner, .truncated, .emptyResult, .notTranslated:
            return nil
        }
    }

    private func reset() {
        captureRecipient = nil
        commandInput = nil
        commandOrigin = nil
        commandOriginHasFocus = nil
        commandTarget = nil
        capture = nil
        transcriber = nil
        recorder = nil
        externalRecording = nil
        escape.stop()
        captureSetup = nil
        level = 0
        overlay.hide()
        state = .idle
        if hotkeyRefreshPending { rebuildHotkeys() }
    }
}
