import Foundation
import Testing
@testable import Untyped

struct InputSettingsTests {
    @Test func legacySettingsRetainModifiersAndDefaultSpeechRules() throws {
        let json = #"{"base_url":"http://localhost/v1","model":"m","api_key":"key","hotkey":"right_option","target_app_hotkey":"right_control"}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.hotkey == .modifier(.rightOption))
        #expect(config.targetAppHotkey == .modifier(.rightControl))
        #expect(config.editHotkey == nil)
        #expect(config.literalHotkey == nil)
        #expect(config.voiceCommandRules.editPhrases == ["수정"])
        #expect(config.voiceCommandRules.submitPhrases == ["보내"])
    }

    @Test func chordsAndSeparateVoiceRulesRoundTrip() throws {
        var config = AppConfig.defaultConfig
        config.editHotkey = .chord(ShortcutChord(key: .e, modifiers: [.command, .shift]))
        config.literalHotkey = .chord(ShortcutChord(key: .d, modifiers: [.command, .shift]))
        config.voiceCommandRules.editPhrases = ["고쳐", "수정해"]
        config.voiceCommandRules.submitEnabled = false
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(AppConfig.self, from: data) == config)
        #expect(config.inputValidationError == nil)
        #expect(config.recordingShortcuts[.edit] == config.editHotkey)
        #expect(config.recordingShortcuts[.literal] == config.literalHotkey)
    }

    @Test func conflictingBindingsCannotBeSavedOrInstalledTwice() {
        var config = AppConfig.defaultConfig
        config.editHotkey = config.hotkey
        #expect(config.inputValidationError != nil)
        #expect(config.recordingShortcuts[.edit] == nil)
        config.editHotkey = .chord(ShortcutChord(key: .e, modifiers: [.option, .command]))
        #expect(config.inputValidationError != nil)
        #expect(config.recordingShortcuts[.edit] == nil)
    }

    @Test(arguments: [
        ("\"ja\"", TranslationTarget.japanese), ("\"zh-Hans\"", .simplifiedChinese), ("\"fr\"", .english), ("3", .english),
    ])
    func unknownTranslateTargetFallsBackToEnglish(value: String, expected: TranslationTarget) throws {
        let json = #"{"base_url":"http://localhost/v1","model":"m","api_key":"keep","translate_target":\#(value)}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.translateTarget == expected)
        #expect(config.apiKey == "keep")
    }

    @Test func translateShortcutRoundTripsAndIsInstalled() throws {
        var config = AppConfig.defaultConfig
        #expect(config.recordingShortcuts[.translate] == nil)
        config.translateHotkey = .chord(ShortcutChord(key: .t, modifiers: [.command, .shift]))
        config.translateTarget = .japanese
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(AppConfig.self, from: data) == config)
        #expect(config.inputValidationError == nil)
        #expect(config.recordingShortcuts[.translate] == config.translateHotkey)
    }

    @Test func translateShortcutYieldsToExistingKeys() throws {
        let json = #"{"base_url":"http://localhost/v1","model":"m","api_key":"keep","literal_hotkey":"right_command","translate_hotkey":"right_command"}"#
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(decoded.literalHotkey == .modifier(.rightCommand))
        #expect(decoded.translateHotkey == nil)

        var config = AppConfig.defaultConfig
        config.translateHotkey = config.hotkey
        #expect(config.inputValidationError?.contains("번역 전용") == true)
        #expect(config.recordingShortcuts[.translate] == nil)
    }

    @Test func invalidOptionalShortcutDoesNotDiscardOtherSettings() throws {
        let json = #"{"base_url":"http://localhost/v1","model":"m","api_key":"keep","edit_hotkey":{"unknown":true},"literal_hotkey":"right_option"}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.apiKey == "keep")
        #expect(config.editHotkey == nil)
        #expect(config.literalHotkey == nil)
    }
}
