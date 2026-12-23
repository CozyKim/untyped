import Foundation

/// 말소리가 다듬은 문장이 되기까지의 경로.
enum TranscriptionBackend: String, Codable, CaseIterable, Sendable {
    /// 2단계 — Apple의 기기 내 SpeechAnalyzer로 전사한 뒤 LLM이 텍스트를 다듬는다. 기본값.
    case apple
    /// 1단계 — 녹음 오디오를 다듬기 서버의 LLM에 보내 전사와 다듬기를 한 요청으로 한다.
    /// 모델이 오디오 입력을 받아야 한다(예: gemma-4-e2b-it). SpeechAnalyzer는 쓰지 않는다.
    case llmAudio = "llm_audio"
    /// STT만 — SpeechAnalyzer 전사를 다듬지 않고 그대로 넣는다. 다듬기 서버가 필요 없다.
    case appleOnly = "apple_only"
    /// 2단계 — 녹음을 외부 STT 서버로 전사한 뒤 LLM이 텍스트를 다듬는다. SpeechAnalyzer는
    /// 말소리가 있었는지 판단하는 데만 쓴다.
    case externalSTT = "external_stt"

    /// LLM이 텍스트를 만드는 경로인지. 예열, 메뉴의 서버 안내, 다듬기 요청이 모두 이 값으로 갈린다.
    var refinesText: Bool { self != .appleOnly }
}

/// 앱 하나에 지정한 말투.
struct AppTone: Codable, Equatable, Sendable {
    var bundleID: String
    var tone: Tone

    private enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case tone
    }
}

/// 사용자 설정. ~/Library/Application Support/Untyped/config.json에서 읽고 쓴다.
///
/// GUI 앱은 셸 환경변수를 물려받지 않으므로 API 키 같은 값은 환경변수로 전달할
/// 수 없다. 사용자가 직접 편집할 수 있는 파일로 대신하고, 설정 창은 이 파일의
/// 편집기다.
///
/// 다른 애플리케이션의 설정 파일(예: oMLX 자신의 ~/.omlx/settings.json)은 절대
/// 읽지 않는다 — 다듬기는 특정 서버가 아니라 OpenAI 호환 API를 쓰는 어떤 서버에도
/// 붙을 수 있어야 하기 때문이다.
struct AppConfig: Codable, Equatable, Sendable {
    var baseURL: URL
    var model: String
    var apiKey: String
    var hotkey: KeyboardShortcut
    var toggleEnabled: Bool
    /// 이전에 입력한 내용을 편집하거나 명시적으로 Return을 누르는 음성 명령.
    var voiceCommandsEnabled: Bool = true
    var voiceCommandRules = VoiceCommandRules()
    var editHotkey: KeyboardShortcut? = nil
    var literalHotkey: KeyboardShortcut? = nil
    var translateHotkey: KeyboardShortcut? = nil
    /// 번역 전용 키로 말했을 때 옮길 언어.
    var translateTarget: TranslationTarget = .english
    /// 받아쓴 글의 말투를 맞출 앱. 없는 앱은 지금까지의 받아쓰기 그대로다.
    var appTones: [AppTone] = []
    /// nil이면 앱의 기본 프롬프트를 쓴다. 기본값과 같은 텍스트는 저장하지 않는다 —
    /// 파일에 박아 두면 나중에 기본 프롬프트가 개선돼도 한 번도 손대지 않은 사용자가
    /// 옛 프롬프트에 묶인다.
    var systemPrompt: String? = nil
    /// few-shot 예시를 프롬프트 뒤에 붙일지. 성격이 다른 프롬프트(예: 번역)는
    /// 예시가 지시보다 세게 작용해 무시되므로 끌 수 있어야 한다.
    var includeExamples: Bool = true
    /// 다듬기 응답의 최대 토큰. 결과가 이보다 길면 잘린 문장 대신 원본 전사를 넣는다.
    var maxTokens: Int = 900
    /// 받아쓰기마다 원문과 결과를 로그 파일에 남길지. 말한 내용이 전부 남으므로 끌 수 있다.
    var logEnabled: Bool = true
    /// 다듬기 대기 시간의 기본 초. 여기에 녹음 길이의 40%가 더해진다.
    var refineTimeoutSeconds: Int = 4
    /// 앱으로 보내기 단축키. nil이면 기능이 꺼진다. 기본 단축키와 같은 키는 디코딩 시
    /// nil로 읽는다 — 같은 키에 모니터 두 개가 붙으면 한 번의 눌림이 두 이벤트로 들어온다.
    var targetAppHotkey: KeyboardShortcut? = nil
    /// 앱으로 보내기의 대상 앱 bundle ID. 이름·아이콘은 저장하지 않고 표시할 때마다
    /// bundle ID로 조회한다 — 앱이 이름을 바꾸거나 삭제돼도 파일이 낡지 않는다.
    var targetAppBundleID: String? = nil
    /// 넣은 뒤 Return을 누를지. 채팅 앱에 바로 전송할 때 쓴다. 터미널이면 명령이 실행되므로
    /// 기본은 꺼짐이다.
    var pressReturn: Bool = false
    /// 앱으로 보내기로 넣은 뒤 Return을 누를지. 기본 단축키 경로와 독립이다.
    var targetAppPressReturn: Bool = false
    /// 다듬기 실패로 원본 전사가 들어간 경우에도 Return을 누를지. 두 경로에 모두 적용된다.
    /// 원본에는 군말·정정이 남아 있을 수 있어 보내기 전에 손볼 기회를 주는 것이 기본이다.
    var pressReturnOnFallback: Bool = false
    /// 전사 경로. 1단계(LLM 오디오)는 실패하면 넣을 원본이 없어 아무것도 넣지 않으므로
    /// 기본은 Apple 2단계다.
    var transcriptionBackend: TranscriptionBackend = .apple
    /// 외부 STT 서버 주소. nil이면 다듬기 서버를 함께 쓴다.
    var speechBaseURL: URL? = nil
    var speechModel: String = ""
    var speechAPIKey: String = ""
    /// 말하는 동안 외부 STT가 알아들은 글자를 보여줄지. 같은 녹음을 여러 번 보내므로 요금을 내는 서버에서는 끌 수 있다.
    var speechPreviewEnabled: Bool = true
    /// 키를 누를 때 다듬기 서버를 예열할지(health 확인 뒤 필요하면 1토큰 요청). 모델이 항상
    /// 올라와 있는 서버에서는 녹음 시작과 겹치는 요청이 부하만 되므로 끌 수 있다.
    var warmUpEnabled: Bool = true
    /// 다듬기 서버의 모델이 유휴 TTL로 내려가지 않게 주기적으로 1토큰 요청을 보낼지. 서버가 모델을
    /// 고정(pin)할 수 없는 환경을 위한 것이라 기본은 꺼짐이다 — 기존 사용자의 서버에 갑자기
    /// 주기적인 요청이 가면 안 된다.
    var keepAliveEnabled: Bool = false
    /// keepalive 요청 간격. 서버의 유휴 언로드 시간보다 짧아야 효과가 있다.
    var keepAliveInterval: KeepAliveInterval = .fiveMinutes

    private enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case model
        case apiKey = "api_key"
        case hotkey
        case toggleEnabled = "toggle_enabled"
        case voiceCommandsEnabled = "voice_commands_enabled"
        case voiceCommandRules = "voice_command_rules"
        case editHotkey = "edit_hotkey"
        case literalHotkey = "literal_hotkey"
        case translateHotkey = "translate_hotkey"
        case translateTarget = "translate_target"
        case appTones = "app_tones"
        case systemPrompt = "system_prompt"
        case includeExamples = "include_examples"
        case maxTokens = "max_tokens"
        case logEnabled = "log_enabled"
        case refineTimeoutSeconds = "refine_timeout_seconds"
        case targetAppHotkey = "target_app_hotkey"
        case targetAppBundleID = "target_app_bundle_id"
        case pressReturn = "press_return"
        case targetAppPressReturn = "target_app_press_return"
        case pressReturnOnFallback = "press_return_on_fallback"
        case transcriptionBackend = "transcription_backend"
        case speechBaseURL = "speech_base_url"
        case speechModel = "speech_model"
        case speechAPIKey = "speech_api_key"
        case speechPreviewEnabled = "speech_preview_enabled"
        case warmUpEnabled = "warm_up_enabled"
        case keepAliveEnabled = "keep_alive_enabled"
        case keepAliveInterval = "keep_alive_interval_minutes"
    }

    static let defaultConfig = AppConfig(
        baseURL: URL(string: "http://127.0.0.1:8081/v1")!,
        model: "gemma-4-e2b-it-8bit",
        apiKey: "",
        hotkey: .rightOption,
        toggleEnabled: true
    )

    /// 빈 문자열은 "키 없음"으로 취급한다. 키를 요구하지 않는 서버에서는
    /// Authorization 헤더를 안 보내는 것이 유효한 상태다.
    var apiKeyOrNil: String? { apiKey.isEmpty ? nil : apiKey }

    /// 설정 파일의 실제 경로. 읽기·쓰기와 설정 창의 Finder 열기가 함께 쓴다.
    static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Untyped", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    /// 설정 파일을 읽는다. 파일이 없으면 이 기기를 위한 기본값으로 새로 만든다.
    /// 파일이 있지만 권한이 없거나 JSON이 잘못됐으면 기본값으로 대체한다 —
    /// 앱이 멈추거나 다듬기가 조용히 깨진 채로 남는 일은 없어야 한다.
    static func loadOrCreateDefault() -> AppConfig {
        guard let fileURL else { return defaultConfig }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            do {
                try save(defaultConfig, to: fileURL)
            } catch {
                // 기본 파일 생성에 실패해도 메모리 상의 기본값으로 계속 동작한다.
                NSLog("[AppConfig] 기본 설정 파일 생성 실패: %@", String(describing: error))
            }
            return defaultConfig
        }
        return load(from: fileURL) ?? defaultConfig
    }

    /// 파일이 없거나 읽을 수 없거나 JSON이 잘못됐으면 nil.
    static func load(from url: URL) -> AppConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AppConfig.self, from: data)
    }

    static func save(_ config: AppConfig) throws {
        guard let fileURL else { throw CocoaError(.fileNoSuchFile) }
        try save(config, to: fileURL)
    }

    /// 디렉터리는 0700, 파일은 0600으로 만든다. API 키가 담기므로 소유자 외에는
    /// 읽을 수 없어야 한다. 호출자가 오류를 로그에 남길 때는 error만 남기고
    /// 설정값은 넣지 않는다.
    static func save(_ config: AppConfig, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        guard FileManager.default.createFile(
            atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

extension AppConfig {
    private var configuredRecordingShortcuts: [(RecordingRoute, KeyboardShortcut)] {
        var result: [(RecordingRoute, KeyboardShortcut)] = [(.frontmost, hotkey)]
        if let targetAppHotkey { result.append((.targetApp, targetAppHotkey)) }
        if let editHotkey { result.append((.edit, editHotkey)) }
        if let literalHotkey { result.append((.literal, literalHotkey)) }
        if let translateHotkey { result.append((.translate, translateHotkey)) }
        return result
    }

    /// 직접 편집한 설정에서도 중복된 이벤트 모니터를 설치하지 않는다.
    var recordingShortcuts: [RecordingRoute: KeyboardShortcut] {
        var result: [RecordingRoute: KeyboardShortcut] = [:]
        for (route, key) in configuredRecordingShortcuts where key.isValid {
            if !result.values.contains(where: { key.conflicts(with: $0) }) { result[route] = key }
        }
        return result
    }

    var inputValidationError: String? {
        if voiceCommandsEnabled, let error = voiceCommandRules.validationError { return error }
        let bindings = configuredRecordingShortcuts
        for (index, (route, key)) in bindings.enumerated() {
            guard key.isValid else { return "\(route.displayName): 조합키에는 수식키와 일반 키를 지정하세요" }
            for (otherRoute, otherKey) in bindings.prefix(index) where key.conflicts(with: otherKey) {
                return "\(otherRoute.displayName)와 \(route.displayName) 단축키가 겹칩니다. 단독 수식키를 조합키에 함께 쓰는 경우도 구분해 주세요."
            }
        }
        return nil
    }

    /// base_url·model·api_key 뒤에 추가된 필드들은 기존 파일에 없을 수 있다.
    /// hotkey가 모르는 문자열이어도 기본값으로 읽는다 — 이 필드 하나 때문에 파일
    /// 전체가 거부되어 API 키까지 기본값으로 대체되면 안 된다.
    ///
    /// 구조체 본문 안에 init을 쓰면 멤버별 init이 합성되지 않아 extension에 둔다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try container.decode(URL.self, forKey: .baseURL)
        model = try container.decode(String.self, forKey: .model)
        apiKey = try container.decode(String.self, forKey: .apiKey)
        hotkey = (try? container.decodeIfPresent(KeyboardShortcut.self, forKey: .hotkey)) ?? Self.defaultConfig.hotkey
        toggleEnabled = try container.decodeIfPresent(Bool.self, forKey: .toggleEnabled)
            ?? Self.defaultConfig.toggleEnabled
        systemPrompt = try container.decodeIfPresent(String.self, forKey: .systemPrompt)
        voiceCommandsEnabled = try container.decodeIfPresent(Bool.self, forKey: .voiceCommandsEnabled)
            ?? Self.defaultConfig.voiceCommandsEnabled
        voiceCommandRules = (try? container.decodeIfPresent(VoiceCommandRules.self, forKey: .voiceCommandRules)) ?? .init()
        includeExamples = try container.decodeIfPresent(Bool.self, forKey: .includeExamples)
            ?? Self.defaultConfig.includeExamples
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens)
            ?? Self.defaultConfig.maxTokens
        logEnabled = try container.decodeIfPresent(Bool.self, forKey: .logEnabled)
            ?? Self.defaultConfig.logEnabled
        refineTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .refineTimeoutSeconds)
            ?? Self.defaultConfig.refineTimeoutSeconds
        targetAppHotkey = try? container.decodeIfPresent(KeyboardShortcut.self, forKey: .targetAppHotkey)
        if targetAppHotkey?.conflicts(with: hotkey) == true { targetAppHotkey = nil }
        editHotkey = try? container.decodeIfPresent(KeyboardShortcut.self, forKey: .editHotkey)
        if let key = editHotkey, [hotkey, targetAppHotkey].compactMap({ $0 }).contains(where: { key.conflicts(with: $0) }) {
            editHotkey = nil
        }
        literalHotkey = try? container.decodeIfPresent(KeyboardShortcut.self, forKey: .literalHotkey)
        if let key = literalHotkey, [hotkey, targetAppHotkey, editHotkey].compactMap({ $0 }).contains(where: { key.conflicts(with: $0) }) {
            literalHotkey = nil
        }
        translateHotkey = try? container.decodeIfPresent(KeyboardShortcut.self, forKey: .translateHotkey)
        if let key = translateHotkey,
           [hotkey, targetAppHotkey, editHotkey, literalHotkey].compactMap({ $0 }).contains(where: { key.conflicts(with: $0) }) {
            translateHotkey = nil
        }
        // 문자열이 아니거나 모르는 언어여도 파일 전체를 거부하지 않고 기본값으로 읽는다.
        translateTarget = (try? container.decodeIfPresent(TranslationTarget.self, forKey: .translateTarget))
            ?? Self.defaultConfig.translateTarget
        // 잘못된 항목만 버린다. 같은 앱이 여러 번 나오면 첫 항목을 쓴다.
        let tones = (try? container.decodeIfPresent([LossyAppTone].self, forKey: .appTones))?.compactMap(\.value) ?? []
        for entry in tones where !entry.bundleID.isEmpty && !appTones.contains(where: { $0.bundleID == entry.bundleID }) {
            appTones.append(entry)
        }
        let rawTargetAppBundleID = try container.decodeIfPresent(String.self, forKey: .targetAppBundleID)
        targetAppBundleID = (rawTargetAppBundleID?.isEmpty ?? true) ? nil : rawTargetAppBundleID
        pressReturn = try container.decodeIfPresent(Bool.self, forKey: .pressReturn)
            ?? Self.defaultConfig.pressReturn
        targetAppPressReturn = try container.decodeIfPresent(Bool.self, forKey: .targetAppPressReturn)
            ?? Self.defaultConfig.targetAppPressReturn
        pressReturnOnFallback = try container.decodeIfPresent(Bool.self, forKey: .pressReturnOnFallback)
            ?? Self.defaultConfig.pressReturnOnFallback
        // hotkey와 같은 규칙 — 모르는 문자열이면 기본값. 파일 전체를 거부하지 않는다.
        let rawBackend = try container.decodeIfPresent(String.self, forKey: .transcriptionBackend)
        transcriptionBackend = rawBackend.flatMap(TranscriptionBackend.init(rawValue:))
            ?? Self.defaultConfig.transcriptionBackend
        speechBaseURL = try? container.decodeIfPresent(URL.self, forKey: .speechBaseURL)
        speechModel = (try? container.decodeIfPresent(String.self, forKey: .speechModel)) ?? ""
        speechAPIKey = (try? container.decodeIfPresent(String.self, forKey: .speechAPIKey)) ?? ""
        speechPreviewEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .speechPreviewEnabled))
            ?? Self.defaultConfig.speechPreviewEnabled
        warmUpEnabled = try container.decodeIfPresent(Bool.self, forKey: .warmUpEnabled)
            ?? Self.defaultConfig.warmUpEnabled
        keepAliveEnabled = try container.decodeIfPresent(Bool.self, forKey: .keepAliveEnabled)
            ?? Self.defaultConfig.keepAliveEnabled
        // 선택지에 없는 분 값이면 기본값. 켜짐 여부는 그대로 둔다.
        let rawInterval = try container.decodeIfPresent(Int.self, forKey: .keepAliveInterval)
        keepAliveInterval = rawInterval.flatMap(KeepAliveInterval.init(rawValue:))
            ?? Self.defaultConfig.keepAliveInterval
    }
}

extension AppConfig {
    /// 넣은 뒤 Return을 누를지. 경로별 토글이 켜져 있어야 하고, 원본 전사가 들어간 경우는
    /// 따로 허용했을 때만 누른다.
    func pressesReturn(for destination: InsertDestination, outcome: RefineOutcome) -> Bool {
        let enabled = switch destination {
        case .frontmost: pressReturn
        case .targetApp: targetAppPressReturn
        }
        guard enabled else { return false }
        if case .fallback = outcome { return pressReturnOnFallback }
        return true
    }
}

extension AppConfig {
    /// 외부 STT 요청을 보낼 곳. 다듬기 서버의 키는 주소가 같을 때만 함께 쓴다 — 다른 서비스에 키가 새면 안 된다.
    var speechServer: SpeechServer {
        let url = speechBaseURL ?? baseURL
        let sharedKey = url == baseURL ? apiKeyOrNil : nil
        return SpeechServer(
            baseURL: url, model: speechModel, apiKey: speechAPIKey.isEmpty ? sharedKey : speechAPIKey
        )
    }
}

extension AppConfig {
    /// 다듬기 서버에 연결할 수 없을 때 메뉴에 보일 안내.
    var refinerDownNotice: String? {
        let insertsRaw: Bool
        switch transcriptionBackend {
        // 서버가 꺼져 있는 것이 정상이라 안내하지 않는다.
        case .appleOnly: return nil
        case .apple: insertsRaw = true
        case .llmAudio: insertsRaw = false
        // 전사까지 같은 서버가 맡으면 원본도 없다.
        case .externalSTT: insertsRaw = speechServer.baseURL != baseURL
        }
        return "다듬기 서버에 연결할 수 없음 — " + (insertsRaw ? "원본 받아쓰기만 삽입됩니다" : "받아쓰기가 삽입되지 않습니다")
    }
}

extension AppConfig {
    /// keepalive 요청 간격. 꺼져 있으면 nil — 스케줄러는 이 값 하나만 보고 루프를 돌릴지 정한다.
    var keepAlivePeriod: Duration? { keepAliveEnabled ? keepAliveInterval.duration : nil }
}

extension AppConfig {
    /// 말투를 지정한 앱에 받아쓸 때 쓰는 프롬프트.
    func tonePrompt(_ tone: Tone) -> PromptSpec {
        TonePrompt.spec(for: tone, customSystemPrompt: systemPrompt, includeExamples: includeExamples)
    }

    /// 말투를 맞출 앱을 정중하게로 더한다. 이미 있으면 고른 말투를 지키고 false를 돌려준다.
    mutating func addTone(forApp bundleID: String) -> Bool {
        guard !appTones.contains(where: { $0.bundleID == bundleID }) else { return false }
        appTones.append(AppTone(bundleID: bundleID, tone: .formal))
        return true
    }

    /// 받아쓰기를 다듬을 때 쓰는 프롬프트. 직접 고친 프롬프트에도 예시는 설정이 켜져 있으면 붙인다.
    var dictationPrompt: PromptSpec {
        PromptSpec(
            system: systemPrompt ?? RefinementPrompt.defaultSystemPrompt,
            examples: includeExamples ? RefinementPrompt.examples : []
        )
    }
}

/// 디코딩에 실패해도 던지지 않아, 배열의 나머지 항목을 계속 읽게 한다.
private struct LossyAppTone: Decodable {
    let value: AppTone?

    init(from decoder: any Decoder) {
        value = try? AppTone(from: decoder)
    }
}
