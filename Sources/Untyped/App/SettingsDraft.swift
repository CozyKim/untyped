import Foundation

/// 파일에 바로 반영하지 않는 설정 초안과 마지막으로 저장한 편집값.
/// URL·프롬프트의 파싱 전 문자열과 파일 밖의 로그인 항목도 변경 감지에 포함한다.
struct SettingsDraft {
    var config: AppConfig
    var baseURLText: String
    /// 비우면 외부 STT도 다듬기 서버를 쓴다.
    var speechURLText: String
    var promptText: String
    var launchAtLogin: Bool
    private var savedValues: Values

    init(config: AppConfig, launchAtLogin: Bool) {
        self.config = config
        baseURLText = config.baseURL.absoluteString
        speechURLText = config.speechBaseURL?.absoluteString ?? ""
        promptText = config.systemPrompt ?? RefinementPrompt.defaultSystemPrompt
        self.launchAtLogin = launchAtLogin
        savedValues = Values(
            config: config, baseURLText: baseURLText, speechURLText: speechURLText,
            promptText: promptText, launchAtLogin: launchAtLogin
        )
    }

    var hasUnsavedChanges: Bool { values != savedValues }

    /// 파일 저장·적용과 로그인 항목 갱신이 모두 성공한 뒤에만 호출한다.
    mutating func markSaved() { savedValues = values }

    struct ValidationError: Error {
        let message: String
    }

    /// 검증 실패가 초안의 숨은 config 값까지 바꾸지 않도록 복사본을 정규화한다.
    func validatedConfig() throws(ValidationError) -> AppConfig {
        var config = config
        guard let url = Self.serverURL(baseURLText) else {
            throw ValidationError(message: "서버 주소가 올바르지 않습니다")
        }
        config.baseURL = url
        config.speechModel = config.speechModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesExternalSTT = config.transcriptionBackend == .externalSTT
        if usesExternalSTT, config.speechModel.isEmpty {
            throw ValidationError(message: "음성 인식 모델을 입력하세요")
        }
        if speechURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.speechBaseURL = nil
        } else if let speechURL = Self.serverURL(speechURLText) {
            config.speechBaseURL = speechURL
        } else if usesExternalSTT {
            throw ValidationError(message: "음성 인식 서버 주소가 올바르지 않습니다")
        } else {
            // 보이지 않는 입력란 때문에 저장을 막지 않는다. 새 키가 예전 주소와 짝지어지지 않게 셋을 함께 되돌린다.
            let saved = savedValues.config
            config.speechBaseURL = saved.speechBaseURL
            config.speechModel = saved.speechModel
            config.speechAPIKey = saved.speechAPIKey
        }
        guard config.maxTokens >= 1 else {
            throw ValidationError(message: "최대 출력 토큰은 1 이상이어야 합니다")
        }
        guard config.refineTimeoutSeconds >= 1 else {
            throw ValidationError(message: "다듬기 대기 시간은 1초 이상이어야 합니다")
        }
        let prompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw ValidationError(message: "프롬프트가 비어 있습니다")
        }
        config.voiceCommandRules = config.voiceCommandRules.normalized
        if let validationError = config.inputValidationError {
            throw ValidationError(message: validationError)
        }
        if config.targetAppHotkey != nil, config.targetAppBundleID == nil {
            throw ValidationError(message: "대상 앱을 선택하세요")
        }
        config.systemPrompt = prompt == RefinementPrompt.defaultSystemPrompt ? nil : prompt
        return config
    }

    private static func serverURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme, !scheme.isEmpty,
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }

    private var values: Values {
        Values(
            config: config, baseURLText: baseURLText, speechURLText: speechURLText,
            promptText: promptText, launchAtLogin: launchAtLogin
        )
    }

    private struct Values: Equatable {
        let config: AppConfig
        let baseURLText: String
        let speechURLText: String
        let promptText: String
        let launchAtLogin: Bool
    }
}
