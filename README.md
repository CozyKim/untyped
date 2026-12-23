English | [한국어](README.ko.md)

<p align="center"><img src="Scripts/icon-previews/b-speech-cursor.png" width="128" alt="Untyped icon"></p>

# Untyped

**Speak, and a cleaned-up sentence lands at your cursor.** A macOS menu-bar dictation app that runs entirely on your machine — on-device speech recognition plus a local LLM that strips fillers, applies your mid-sentence corrections, and restores the English tech terms you said in Korean.

![Platform](https://img.shields.io/badge/platform-macOS%2026-blue) ![Swift](https://img.shields.io/badge/Swift-6.3-orange) ![Dependencies](https://img.shields.io/badge/dependencies-none-brightgreen) ![License](https://img.shields.io/badge/license-MIT-lightgrey)

```
You hold the key and say:
  "어 내일 아침에 자료를 보내드릴게요 아니 오늘 저녁에 보내드릴게요"

Untyped inserts:
  "오늘 저녁에 자료를 보내드릴게요."
```

> The app is built for Korean speech and its UI is in Korean. Everything else — settings file, logs, build — is documented here in English.

## Features

- **Hold-to-talk, or tap to toggle.** One standalone modifier key (right ⌥ by default) — never collides with other apps' shortcuts. Works in any app that accepts ⌘V.
- **Refinement that respects what you meant.** "Wait, no, tonight" removes what came before it. Fillers ("어", "음") vanish. Korean-transliterated dev terms come back as `deploy`, `staging`, `PR`.
- **Nothing leaves your Mac.** Transcription is Apple's on-device `SpeechAnalyzer`; refinement goes to a local OpenAI-compatible server (oMLX, Ollama, LM Studio…).
- **Never blocks you.** If the LLM is slow, down, or truncates, the raw transcript is inserted instead and the overlay tells you why.
- **Editable prompt, inspectable log.** Change the system prompt in Settings; every dictation (raw → result) is logged locally.

## How it works

```
right ⌥ down ──▶ mic (AVAudioEngine) ──▶ SpeechAnalyzer (on-device, ko-KR)
                                                   │ raw transcript
                                                   ▼
                                  local LLM  /v1/chat/completions
                                  (4 rules + glossary + 10 few-shot pairs)
                                                   │ refined text   (timeout / error → raw)
                                                   ▼
                                   clipboard ──▶ synthesized ⌘V ──▶ new text retained
```

While the key is held, other apps' audio output is muted so it does not bleed into the mic.

## Getting started

### Prerequisites

- macOS 26 or later, Apple Silicon
- Xcode 26 (Swift 6.3) for `swift build`
- An OpenAI-compatible chat server for refinement. Default: `http://127.0.0.1:8081/v1`, model `gemma-4-e2b-it-8bit` (oMLX). Without a server the app still works — it inserts the raw transcript.

### Build and run

```sh
./Scripts/bundle.sh      # swift build → assembles build/Untyped.app → codesign
open build/Untyped.app
```

There is no `.xcodeproj`; the app is a SwiftPM package plus an assembly script.

### Permissions

On first launch the menu shows two "allow…" items:

| Permission | Why |
|---|---|
| Microphone | recording |
| Accessibility | the synthesized ⌘V that inserts text. Without it you get transcription but nothing is inserted |

<details>
<summary><b>Code signing (why Accessibility keeps asking after rebuilds)</b></summary>

`Scripts/bundle.sh` signs with a local self-signed certificate named `TypelessLike Local Dev` (code-signing only) if it exists in your keychain, and falls back to ad-hoc signing with a warning.

Ad-hoc signing changes the designated requirement on every build, and macOS keys the Accessibility grant to that requirement — so you would re-approve after every rebuild. A self-signed certificate keeps it stable; approve once.

Create it in Keychain Access → Certificate Assistant → Create a Certificate…, name `TypelessLike Local Dev`, type *Code Signing*. No trust settings are needed. (The name predates the app's rename; to use a different name, change it in `Scripts/bundle.sh`.)
</details>

## Usage

The menu-bar mic icon shows state: idle, listening, refining.

| Action | Result |
|---|---|
| **Hold** the key, speak, release | On release: transcribe → refine → insert |
| **Tap** (< 250 ms) | Starts toggle recording; tap again to stop (can be disabled) |
| **Send-to-app key** (optional second key) | Same hold/tap, but the result goes into a configured app: switch to it → paste → switch back. Shows a notice and does not start recording if that app is not running |

A floating waveform appears at the bottom of the screen while listening and turns into a spinner while refining. With the two-step (Apple) backend, the words recognised so far appear under the waveform as you speak (last two lines) — a fast, tentative transcript that can differ from the final one; it disappears when you release the key and is never inserted or logged. With external STT, you see what that model has recognised so far (see [External STT](#external-stt)). The one-step (LLM audio) backend has no interim transcript, so nothing is shown there. Press Esc while listening to throw the recording away; that Esc never reaches the front app, though an app with secure keyboard entry on may keep it from being caught. If the raw transcript was inserted instead of a refined one, a notice explains why for 2.5 s — e.g. *다듬기 시간 초과 — 원본 삽입* (refinement timed out — raw inserted).

### Voice editing and submission

Use the existing recording shortcut to speak a command. **기본 단축키에서 음성 명령 구분** (recognize voice commands with the default shortcut) is enabled by default.

- **“수정, 내일을 오늘로 바꿔”** edits “tomorrow” to “today” in the current input field, including previous dictation and manual edits. You can also request sentence edits or deletion.
- **“보내”** posts Return once without inserting the command word. In a terminal this executes the current command.
- Editing requires “수정” at the beginning followed by whitespace or punctuation. Submission requires the standalone word “보내”; ordinary prose containing these words stays dictation. Bare “수정” prompts you to include an instruction.

The full field provides context to the model, which returns only exact original fragments and replacements. Untyped resolves unique anchors, trims unchanged surrounding text and pastes into the selected minimal ranges. Other characters are preserved locally. Missing, repeated or overlapping anchors are rejected before any mutation.

Editing needs the refinement server and a field readable and selectable through Accessibility. Unsupported fields, password fields and xterm helper inputs are not edited; explicit submission can still post Return to a focused xterm input. Commands are pinned to the field at recording start and stop if focus or contents change. Failed or truncated edit requests leave the original text untouched. The target-app shortcut applies commands to its configured app.

For a dictate → edit → send workflow, turn off automatic Return for both shortcuts. Those settings remain independent. Disable voice commands to dictate the command words literally. Apple STT-only mode can submit without an LLM, but editing still needs the configured server.

With LLM audio and voice commands enabled, audio is first transcribed verbatim and ordinary dictation is then refined in a separate request. Disable voice commands to retain the original single-request audio path. Successful edit logs include the complete edited field; disabling dictation logging also disables command logs.

### Configurable phrases and shortcut chords

Settings → **음성 명령** has independent edit/submit toggles and one trigger phrase per line. Edit phrases match the beginning of speech; submit phrases match the whole utterance. Disable default-shortcut command recognition to dictate all speech as body text through the primary and target-app shortcuts.

Settings → **전용 녹음 단축키** offers optional **AI 수정** (edit), **일반 받아쓰기 전용** (literal dictation) and **번역 전용** (translation) recording keys, all unset initially. The edit key accepts instructions without an edit prefix and applies them to the current field, or [rewrites just the selected text](#rewrite-selection) if there is a selection; the literal key inserts even command words as body text and never automatically presses Return. Existing transcription/refinement settings still apply. The translation key turns Korean speech into the language chosen under **번역할 언어** (English, Japanese or Simplified Chinese), dropping fillers and self-corrections. If the request fails or the reply is still mostly Korean, nothing is inserted, a notice says why, and the transcript is kept in the log. It ignores the custom system prompt and examples setting, never presses Return, and needs the refinement server even when Apple STT is used alone. There is no submit shortcut; use Enter.

<a name="rewrite-selection"></a>
**Rewriting selected text.** Select text in an input field, hold the **AI 수정** key and say what to do with it: “더 정중하게” (more polite), “영어로 번역해줘” (translate to English), “목록으로 바꿔줘” (make it a list), “이거 지워줘” (delete this). `AI 수정 · 선택한 글` shows under the waveform while listening. Without a selection the key makes partial edits as described above, and the spoken “수정, …” command never looks at the selection. The whole field is sent as context, but only the selected range changes, and its leading and trailing whitespace stays as it was. The original text is kept, with a notice, if the request fails, times out or is truncated, if the field changes meanwhile, if the selection changes meanwhile or cannot be found in the field's text, or if it contains an image or attachment. The result is plain text, so bold, links and other formatting in the selection are lost. The time limit grows by 0.02 s per selected character. A result longer than *최대 출력 토큰* is rejected; the default of 900 is roughly 1,600 Korean characters.

Settings → **앱별 말투** sets a tone per app: **정중하게** ends sentences in “-습니다”, **편하게** in “-어요”. The app receiving the keyboard when the key goes down decides the tone; send-to-app uses the target app's. The tone name shows under the waveform while listening. Apps not in the list are left as they are, and editing and translation ignore tones. The LLM applies the tone while refining, so it has no effect with Apple STT alone or when the raw transcript is inserted after a failure.

All five recording keys support a standalone modifier or a modifier/key chord (e.g. ⌘⇧E for edit and ⌘⇧D for literal dictation). Click **키 입력** and press the actual shortcut; a single modifier is captured on release with its left/right identity. Escape, Cancel or leaving Settings preserves the old value. Runtime recording shortcuts are suspended during capture and restored afterward. Click Save to persist the new binding. Chord key events are consumed, not typed into the focused app. Hold/tap-to-toggle works as with the existing key. Modifier-only combinations such as left Shift + right Command preserve each physical side and can coexist with contained standalone bindings; the more specific combination takes over a provisional held recording without starting a second microphone. Failed target-app promotions discard the provisional recording instead of inserting into the original field. Duplicate shortcuts and standalone-modifier/ordinary-key-chord overlaps are rejected: with a bare right Option binding, use chords without Option or change that bare binding to a chord. Ambiguous edit/submit phrases are also rejected. Command rules, shortcuts and prompts saved during a recording take effect from the next recording, preserving the initiating key's release. Old modifier-string configuration remains compatible; chords are encoded as objects containing `key` and `modifiers`.

## Configuration

Menu → **설정…** (Settings). Changes apply on **저장** (Save) without restarting. The file is `~/Library/Application Support/Untyped/config.json` (mode 0600 — it holds your API key).

<details>
<summary><b>All settings</b></summary>

| Setting (UI) | Key | Default | Notes |
|---|---|---|---|
| 서버 주소 | `base_url` | `http://127.0.0.1:8081/v1` | OpenAI-compatible server |
| 모델 | `model` | `gemma-4-e2b-it-8bit` | |
| API 키 | `api_key` | `""` | empty = no `Authorization` header |
| 최대 출력 토큰 | `max_tokens` | `900` | longer results are discarded in favor of the raw transcript rather than inserted truncated |
| 다듬기 대기 시간 | `refine_timeout_seconds` | `4` | plus 40 % of the recording length |
| 키를 누를 때 예열 | `warm_up_enabled` | `true` | on key-down ask `/health` and, if no model is loaded, send the 1-token warm-up request — turn off on a server that always keeps the model resident to avoid a request coinciding with the start of recording |
| 모델 유지 (Keep Alive) | `keep_alive_enabled` | `false` | for servers that cannot pin a model: periodically send the 1-token warm-up request so the model's idle TTL keeps restarting — see [Keep Alive](#keep-alive) |
| 유지 요청 간격 | `keep_alive_interval_minutes` | `5` | one of `1`, `2`, `5`, `10`, `15`, `30`; any other value reads as `5`. Must be shorter than the server's idle-unload time |
| 시스템 프롬프트 | `system_prompt` | *(absent = built-in)* | only written when it differs from the built-in default |
| 기본 예시 포함 | `include_examples` | `true` | the 10 few-shot pairs; turn off for prompts of a different nature (e.g. translation) |
| 단축키 | `hotkey` | `right_option` | one of left/right × `option`, `command`, `control`, `shift` |
| 토글 녹음 | `toggle_enabled` | `true` | off = record only while held |
| 음성으로 수정·보내기 | `voice_commands_enabled` | `true` | “수정, …” edits the field; standalone “보내” posts Return. Editing needs the refinement server |
| 넣은 뒤 Return 누르기 | `press_return` | `false` | press Return after inserting (primary key) — sends the message in chat apps; in a terminal this runs the command |
| 원본 삽입 때도 Return 누르기 | `press_return_on_fallback` | `false` | also press Return when the raw transcript was inserted (refinement failed); applies to both keys |
| 번역 전용 단축키 | `translate_hotkey` | *(absent = off)* | records and inserts a translation; turned off if it conflicts with another key |
| 번역할 언어 | `translate_target` | `en` | `en`, `ja` or `zh-Hans`; any other value reads as `en` |
| 앱별 말투 | `app_tones` | `[]` | list of `{"bundle_id": "com.apple.mail", "tone": "formal"}`; `tone` is `formal` (정중하게, “-습니다”) or `casual` (편하게, “-어요”). Invalid entries are skipped one by one; the first entry for an app wins |
| 앱으로 보내기 단축키 | `target_app_hotkey` | *(absent = off)* | second standalone modifier; must differ from `hotkey` |
| 대상 앱 | `target_app_bundle_id` | *(absent)* | bundle ID of the app to send to, chosen with a file picker in Settings |
| 앱으로 보내기 · 넣은 뒤 Return 누르기 | `target_app_press_return` | `false` | press Return after inserting into the target app |
| 전사 방식 | `transcription_backend` | `apple` | `apple` = two steps: on-device `SpeechAnalyzer` → LLM refines the text. `llm_audio` = one step, no Apple STT: the recording (16 kHz mono WAV, `input_audio` content part) is appended after the same system prompt + few-shot pairs and the model — which must accept audio, e.g. `gemma-4-e2b-it` — returns the refined sentence directly. There is no raw transcript to fall back to: on failure (server down, model rejects audio, timeout = *다듬기 대기 시간* + recording length, truncated/empty) nothing is inserted and the notice/log say why. `external_stt` = two steps, no Apple STT: an external STT model transcribes the recording → LLM refines the text (see [External STT](#external-stt)) |
| 음성 인식 모델 | `speech_model` | `""` | Model name for `external_stt`; required for that path |
| 음성 인식 서버 주소 | `speech_base_url` | *(none = the refinement server)* | URL up to `/audio/transcriptions`, e.g. `http://127.0.0.1:8000/v1` |
| 음성 인식 API 키 | `speech_api_key` | `""` | When empty, the refinement server's key is used only if the address is the same; a different address never receives it |
| 말하는 동안 인식한 글자 보기 | `speech_preview_enabled` | `true` | Show what `external_stt` has recognised while you speak; sends the same audio more than once |
| 받아쓰기 기록 | `log_enabled` | `true` | see [Logs](#logs) |
| 로그인할 때 자동으로 시작 | *(not in the file)* | off | macOS login item (`SMAppService`); the system owns the state, so it also appears under System Settings › General › Login Items |

<a name="external-stt"></a>External STT (`external_stt`): the recording (16 kHz mono WAV) is sent to an OpenAI-compatible `POST /audio/transcriptions`; refinement, translation and voice commands then work exactly as they do on an Apple transcript. The language is fixed to Korean (`ko`). Any local server (e.g. oMLX with a speech-to-text model) or cloud service offering this API works; pointing it at a remote server sends your recordings off the Mac. The timeout is *다듬기 대기 시간* + recording length. If transcription fails, nothing is inserted — it does not silently fall back to Apple — and the notice/log say why. Whether you actually spoke is decided first by Apple's on-device recognizer: external models can make up words such as "네." out of silence, so a recording without speech is not sent and the notice says *말소리 없음*. If that check is unavailable (no Korean Apple model), the recording is sent anyway and no live words are shown. While you speak, everything recorded so far is sent once a second, only when new speech was heard, to show the recognised words. If the server keeps processing a dropped request, a preview still running at key-up delays the final transcript by that much. The inserted text always comes from transcribing the whole recording after key-up. Warm-up and Keep Alive only touch the refinement model, so the first request can time out if the server has unloaded the STT model.

The system prompt is edited in place with a "기본값으로 되돌리기" (reset) button. The few-shot examples are viewable in Settings but live in code: `Sources/Untyped/Refine/RefinementPrompt.swift`.
</details>

## Logs

Each dictation appends raw and refined text to `~/Library/Application Support/Untyped/dictation.log` (mode 0600, rotated to `.1` at 5 MB). Open it from Settings → **로그 파일 보기…**.

```
[2026-09-11 22:10:33] 녹음 7.2초 · 다듬음
소요: STT 0.3초 · 다듬기 1.4초
STT : 어 내일 아침에 회의 자료를 보내드릴게요 아니 오늘 저녁에 보내드릴게요
결과: 오늘 저녁에 회의 자료를 보내드릴게요.
```

The `입력:` line records the destination and send result in the same entry. `전송 완료` means the paste event and any configured Return event were posted; the app does not check whether the recipient accepted the text. Permission, activation, pre-paste focus, clipboard ownership, key event failures, and cancellation are still reported. Open it through Settings → **로그 파일 보기…**. Turning off dictation logging also disables these diagnostics.

The `환경:` line under it records the values that decision was based on. Voice commands that fail also get one. It holds app IDs and element kinds only; field contents and window titles are never read.

```
입력: 현재 앱 · 게시 전 중단 · 텍스트 또는 활성화·포커스 확인 실패 · ⌘V 게시 전 · 녹음을 시작할 때와 다른 패널이 키보드를 쥠
환경: 앞 앱 dev.herdr.app · 키보드 at.studio.AsideBrowser(AXTextArea) · 요소 AXWindow/AXStandardWindow
```

| Field | Meaning |
|---|---|
| `앞 앱` | The app macOS considers frontmost. If `보내려던 앱` is also present, the frontmost app changed along the way |
| `키보드` | The app actually receiving keystrokes. Anything other than `같은 앱` (same app) means another app's floating panel holds the keyboard; `(패널)` means the text was sent to that panel |
| `키보드 앱 조회 실패(code)` · `AXFocused` | The AX error from the system-wide query, and the element's own focus value used instead |
| `요소` | The kind of element focused in the app the text was meant for. If the log says `전송 완료` but no text appeared, check whether this was a text field (`AXTextArea`, `AXTextField`). Some apps, such as terminals, report only a window |
| `눌린 키` · `보안 입력 켜짐` | Modifier keys held at the moment of pasting, and secure input. Only written when present |

Text also goes into floating panels that take the keyboard without becoming the frontmost app, such as Ghostty's quick terminal. The panel must belong to the app that held the keyboard when recording started; if a different panel took it during refinement, nothing is inserted. Voice commands and per-app tones follow the panel too.

Ordinary text fields and terminals/TUIs use the same send path, without receipt polling or timeout warnings. After pasting, the app allows 0.2 seconds for event handling before posting any configured Return. Send-to-app returns to the original app after sending. Dictated text stays on the clipboard so a delayed paste reads the new text. The original clipboard is restored only on a pre-paste failure; text is never resent automatically. Contextual partial edits are the explicit exception: they verify the exact expected field value before applying another range and restore the clipboard after confirmation.

The header carries the recording length; the `소요:` line right under it says where the time after key-up went, per path. `apple`: `STT` is from key-up to the final on-device transcript, `다듬기` is the LLM refinement round trip (on a timeout or error, how long was waited before falling back). `llm_audio`: a single `오디오 다듬기` figure, because transcription and refinement are one request. `external_stt`: `STT` is the transcription request round trip. The line is only present for dictations logged by this version — older entries keep their shape.

Entries recorded with the edit or translation key, or dictated into an app with a tone, carry a `모드:` line under the header, e.g. `모드: 번역 → 영어`, `모드: AI 수정 · 선택한 글` or `모드: 정중하게`. A failed translation keeps the transcript that was not inserted in its `STT :` line.

When the raw transcript was inserted instead, a `원인:` line under the timing says why — the local LLM server was not running (connection refused), the model was still loading (cold start: the warm-up request sent on key-down had not returned), the server answered but too slowly, or an HTTP error:

```
[2026-09-12 22:10:33] 녹음 7.2초 · 원본 (다듬기 시간 초과)
소요: STT 0.3초 · 다듬기 6.9초
원인: 콜드 스타트 — 예열 요청이 9.3초째 응답 없음(모델 로드 중). 대기 상한 6.9초
```

Keep Alive requests never go to this file. Each one leaves a single line in the unified log (Console.app, subsystem-less `[KeepAlive]` prefix): `완료 0.8초`, or `실패 0.0초: 연결 거부 — 로컬 LLM 서버가 실행 중이 아님 — 다음 주기에 다시 시도`. No key, no request or response body.

Since it records everything you say, it can be turned off in Settings.

## Troubleshooting

The log marks fallbacks as `· 원본 (reason)`:

| Reason | Meaning | What to do |
|---|---|---|
| 다듬기 시간 초과 | server too slow | Free memory — under pressure macOS swaps the model out and the first token can take 3–30 s (observed: 29 s for 9 tokens on a 16 GB Mac with 17 GB of swap in use). Untyped pre-warms the server with a 1-token request when recording starts (see *Warm-up and health check* below), but the first dictation after a long idle can still time out. Raising *다듬기 대기 시간* helps too. |
| 최대 토큰 초과 | long utterance | raise *최대 출력 토큰* |
| 다듬기 서버 오류 | server down, wrong URL or key | the menu also shows "연결할 수 없음" |

Prefix caching: the system message is sent byte-identical every request so the server's prefix cache can hit. oMLX caches in 512-token blocks — a prompt shorter than that is never cached, which is fine because it is also cheap to prefill.

Warm-up and health check: on key-down Untyped sends one `GET /health` to the origin of `base_url` (not `/v1/health`, 1 s timeout). oMLX answers like `{"status":"healthy","engine_pool":{"loaded_count":1,…}}`; if the status is HTTP 200 and `loaded_count` is at least 1 the model is already resident, so the 1-token warm-up request is skipped — the load spike that used to coincide with the start of recording goes away. If `loaded_count` is 0 (oMLX returns 503 + `status: "loading"` while loading), `/health` does not exist (Ollama, LM Studio… → 404), or the reply is late or malformed, the warm-up runs exactly as before. There is no periodic polling — one GET per key-down. Turning off *키를 누를 때 예열* in Settings skips both the health check and the warm-up request. Two limitations: the reply does not say *which* model is loaded, so `loaded_count ≥ 1` is taken to mean the configured one; with several models where only another one is resident, the warm-up is skipped and you get a cold start. And "loaded" is whether the server's engine exists — it cannot see that macOS swapped the model out; in that case the swap-in cost is paid during refinement, and the log's `원인:` line says so ("예열을 생략했으나 …").

<a name="keep-alive"></a>Keep Alive (off by default): the warm-up only helps once you press the key — if the server unloads idle models after a TTL and cannot pin one, the first dictation after a break still pays the full load. Turning on *모델 유지 (Keep Alive)* in Settings makes Untyped send the same 1-token `POST /v1/chat/completions` (system prompt + few-shot pairs + `"."`, `max_tokens: 1`, `temperature: 0`) once immediately and then every *유지 요청 간격* (1/2/5/10/15/30 min, default 5), so the model is actually accessed and its `last_access` moves. `GET /health` is deliberately not used for this — it reports state but does not count as access, so it would not stop the TTL. Pick an interval shorter than the server's idle-unload time. Behaviour: one loop, requests never overlap (the next waits for the previous to finish); a tick that lands while a dictation is in progress is skipped, since the refinement request itself touches the model; every request logs one line with its duration; a failure (server down, HTTP error, timeout) is logged with a one-line reason and retried at the next tick — no back-off, no overlay notice, dictation is never blocked; saving Settings cancels the running loop (and any in-flight request) and starts a new one with the new server/interval. Limitations: it keeps the *configured* model warm only insofar as the server loads that model for the request; it cannot see or prevent macOS swapping the model out (the request just pays the swap-in); and a server that loads a model per request with no cache gains nothing but a periodic tiny request.

## Architecture

<details>
<summary><b>Module layout</b></summary>

```
Sources/Untyped/
  App/        MenuBarApp.swift         MenuBarExtra + Settings scene
              SettingsView.swift       settings window
              OverlayPanel.swift       non-activating NSPanel — waveform, spinner, notices
              PermissionStatus.swift   mic / Accessibility checks
              LoginItem.swift          macOS login item (launch at login)
  Core/       DictationState.swift     state machine — pure function
              RecordingMode.swift      decides how this recording is handled from the key and settings — pure function
              ModeExecutor.swift       runs a transcript or audio through that mode
              Coordinator.swift        the only place that wires components together
              AppConfig.swift          config.json read/write
              DictationLog.swift       dictation.log
  Input/      HotkeyKey.swift          the 8 standalone modifier keys and event matching
              HotkeyMonitor.swift      flagsChanged → TriggerEvent
              KeyEventTap.swift        event tap that sees keys before the front app
              EscapeMonitor.swift      Esc cancels a recording
              AudioCapture.swift       AVAudioEngine → audio stream + level
              AudioLevel.swift         RMS
              SystemAudioMuter.swift   mutes other apps' output while recording
  Transcribe/ Transcriber.swift        SpeechAnalyzer → String
              AudioRecorder.swift      PCM buffers → WAV bytes (for `llm_audio` and `external_stt`)
              ExternalTranscriber.swift   WAV bytes → OpenAI-compatible transcription API → String
              ExternalRecording.swift  recording for external STT — speech check and live preview
  Refine/     TextRefiner.swift        protocols, fallback policy, timeouts
              LLMHealth.swift          parse origin/health — skip warm-up when a model is loaded
              KeepAlive.swift          interval choices + the loop that touches the model so its idle TTL restarts
              OpenAICompatibleRefiner.swift   refine text, or refine audio in one request, on the same server
              PromptSpec.swift         system prompt and examples passed with each request
              TranslationPrompt.swift  target languages, translation rules and examples, still-Korean reply check
              TonePrompt.swift         rules and examples for each tone
              VoiceEditPrompt.swift    partial-edit request, and verbatim transcription used to recognise commands
              RewritePrompt.swift      rules and examples for rewriting selected text
              VoiceSelection.swift     checks the selected range and sets outer whitespace aside
              VoiceEditPlan.swift      turns a reply into the ranges to replace
              RefinementPrompt.swift   4 rules + glossary + 10 few-shot pairs; text or audio as the final turn
              MultipartChatMessage.swift  chat message whose content is a string or `input_audio`/`text` parts
  Output/     TextInserter.swift       clipboard write → ⌘V → optional Return (restore only on pre-paste failure)
              TargetApp.swift          activate the configured app → TextInserter → return to the previous app
              KeyboardRecipient.swift  the app receiving keystrokes: frontmost app or floating panel
              FocusReading.swift       values behind the focus check and the 환경 log line
```

Dependencies point one way: `App → Core → { Input, Transcribe, Refine, Output }`. Leaf modules do not know each other; `Coordinator` knows all of them. The state machine (`reduce`) takes the clock as an argument, so it is tested deterministically. Requests use `temperature: 0`. Only the rewrite request adds `chat_template_kwargs: {"enable_thinking": false}`, so the model does not think at length before answering; if the server rejects it with HTTP 400 or 422, the request is sent once more without the field.
</details>

## Development

```sh
swift test
```

After changing a prompt or its examples, print a result table from the configured server. There is no pass mark; read it and judge. Only the sample sentences in the script are sent.

```bash
./Scripts/evaluate-prompts.sh            # all four suites, 1-2 minutes
./Scripts/evaluate-prompts.sh tone       # one suite: dictation, translate, tone or rewrite
MODEL=<model name> ./Scripts/evaluate-prompts.sh
```

Covered: state-machine transitions, RMS, config round-trip / legacy-file compatibility / file permissions, hotkey matching, prompt composition, fallback policy, log entry format including the timing line, the Keep Alive request payload (against a stubbed `URLProtocol`) and scheduler (interval, skip-while-busy, no overlap, failure record and retry, stop/restart, nothing sent when off), and that the transcriber does not hang on empty audio input. Audio capture, global key events, text insertion, the overlay and login-item registration depend on system permissions, hardware and the `.app` bundle and are verified by hand.

Design notes and measurements live in `docs/superpowers/specs/` (kept locally, not tracked).

## Contributing

Issues and pull requests are welcome. Conventions: no external SwiftPM dependencies; keep the one-way dependency direction above; commit messages follow `feat:` / `fix:` / `docs:` prefixes.

## License

[MIT](LICENSE)
