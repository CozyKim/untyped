import Testing
import Foundation
@testable import Untyped

private let t0 = ContinuousClock.now
private let th = Duration.milliseconds(250)

@Test func idleKeyDownStartsHolding() {
    let (s, e) = reduce(.idle, .keyDown, from: .frontmost, now: t0, threshold: th)
    #expect(s == .holding(since: t0, route: .frontmost))
    #expect(e == .startCapture)
}

@Test func idleKeyUpIsIgnored() {
    let (s, e) = reduce(.idle, .keyUp, from: .frontmost, now: t0, threshold: th)
    #expect(s == .idle)
    #expect(e == .none)
}

@Test func shortPressEntersToggled() {
    let now = t0.advanced(by: .milliseconds(249))
    let (s, e) = reduce(
        .holding(since: t0, route: .frontmost), .keyUp, from: .frontmost, now: now, threshold: th
    )
    #expect(s == .toggled(route: .frontmost))
    #expect(e == .none)
}

@Test func longPressStopsImmediately() {
    let now = t0.advanced(by: .milliseconds(250))
    let (s, e) = reduce(
        .holding(since: t0, route: .frontmost), .keyUp, from: .frontmost, now: now, threshold: th
    )
    #expect(s == .processing)
    #expect(e == .stopCaptureAndProcess(.frontmost))
}

@Test func holdingIgnoresRepeatedKeyDown() {
    let (s, e) = reduce(
        .holding(since: t0, route: .frontmost), .keyDown, from: .frontmost,
        now: t0.advanced(by: .seconds(1)), threshold: th
    )
    #expect(s == .holding(since: t0, route: .frontmost))
    #expect(e == .none)
}

@Test func toggledKeyDownStops() {
    let (s, e) = reduce(.toggled(route: .frontmost), .keyDown, from: .frontmost, now: t0, threshold: th)
    #expect(s == .processing)
    #expect(e == .stopCaptureAndProcess(.frontmost))
}

@Test func toggledIgnoresKeyUp() {
    let (s, e) = reduce(.toggled(route: .frontmost), .keyUp, from: .frontmost, now: t0, threshold: th)
    #expect(s == .toggled(route: .frontmost))
    #expect(e == .none)
}

@Test(arguments: [TriggerEvent.keyDown, TriggerEvent.keyUp], RecordingRoute.allCases)
func processingIgnoresEverything(event: TriggerEvent, destination: RecordingRoute) {
    let (s, e) = reduce(.processing, event, from: destination, now: t0, threshold: th)
    #expect(s == .processing)
    #expect(e == .none)
}

@Test func zeroThresholdNeverToggles() {
    // 토글 녹음을 끈 설정은 threshold 0으로 표현된다. 249ms 탭도 즉시 처리로 넘어간다.
    let now = t0.advanced(by: .milliseconds(249))
    let (s, e) = reduce(
        .holding(since: t0, route: .frontmost), .keyUp, from: .frontmost, now: now, threshold: .zero
    )
    #expect(s == .processing)
    #expect(e == .stopCaptureAndProcess(.frontmost))
}

// 앱으로 보내기 키. 녹음을 시작한 키만 그 녹음을 끝낸다.

@Test func targetAppKeyDownStartsHoldingForTargetApp() {
    let (s, e) = reduce(.idle, .keyDown, from: .targetApp, now: t0, threshold: th)
    #expect(s == .holding(since: t0, route: .targetApp))
    #expect(e == .startCapture)
}

@Test func targetAppLongPressProcessesForTargetApp() {
    let now = t0.advanced(by: .milliseconds(300))
    let (s, e) = reduce(
        .holding(since: t0, route: .targetApp), .keyUp, from: .targetApp, now: now, threshold: th
    )
    #expect(s == .processing)
    #expect(e == .stopCaptureAndProcess(.targetApp))
}

@Test func targetAppShortPressKeepsDestinationInToggled() {
    let now = t0.advanced(by: .milliseconds(100))
    let (s, e) = reduce(
        .holding(since: t0, route: .targetApp), .keyUp, from: .targetApp, now: now, threshold: th
    )
    #expect(s == .toggled(route: .targetApp))
    #expect(e == .none)
}

@Test func otherKeyReleaseDoesNotEndHold() {
    // 기본 키로 녹음 중에 앱으로 보내기 키를 눌렀다 떼도 녹음은 계속된다.
    let now = t0.advanced(by: .seconds(1))
    let (s, e) = reduce(
        .holding(since: t0, route: .frontmost), .keyUp, from: .targetApp, now: now, threshold: th
    )
    #expect(s == .holding(since: t0, route: .frontmost))
    #expect(e == .none)
}

@Test func otherKeyPressDoesNotStopToggled() {
    let (s, e) = reduce(.toggled(route: .targetApp), .keyDown, from: .frontmost, now: t0, threshold: th)
    #expect(s == .toggled(route: .targetApp))
    #expect(e == .none)
}

@Test func toggledStopsOnlyByStartingKey() {
    let (s, e) = reduce(.toggled(route: .targetApp), .keyDown, from: .targetApp, now: t0, threshold: th)
    #expect(s == .processing)
    #expect(e == .stopCaptureAndProcess(.targetApp))
}

// 음소거는 마이크 준비(포맷 조회·마이크 시작·분석기 시작, 150ms 이상)가 끝난 뒤에 건다.
// 짧게 눌렀다 떼면 준비가 끝나기 전에 키가 올라와 있으므로, 그 시점의 상태가 "아직 듣는 중"
// 인지로 음소거를 걸지 말지 정한다.

@Test func shortPressInPushToTalkIsNotListeningWhenSetupFinishes() {
    // 토글이 꺼진 설정에서 80ms 눌렀다 뗐다. 준비가 끝났을 때 processing이므로 음소거하면
    // 안 된다 — 걸면 뗀 뒤에 소리가 끊겼다 돌아온다.
    let (down, _) = reduce(.idle, .keyDown, from: .frontmost, now: t0, threshold: .zero)
    let (up, effect) = reduce(
        down, .keyUp, from: .frontmost, now: t0.advanced(by: .milliseconds(80)), threshold: .zero
    )
    #expect(effect == .stopCaptureAndProcess(.frontmost))
    #expect(!up.isListening)
}

@Test func shortPressWithToggleKeepsListening() {
    // 토글 녹음은 뗀 뒤에도 녹음이 이어지므로 준비가 끝나면 음소거한다.
    let (down, _) = reduce(.idle, .keyDown, from: .frontmost, now: t0, threshold: th)
    let (up, _) = reduce(
        down, .keyUp, from: .frontmost, now: t0.advanced(by: .milliseconds(80)), threshold: th
    )
    #expect(up == .toggled(route: .frontmost))
    #expect(up.isListening)
}

@Test func holdingIsListeningAndIdleIsNot() {
    #expect(DictationState.holding(since: t0, route: .targetApp).isListening)
    #expect(!DictationState.idle.isListening)
}

// 중간 전사 미리보기는 지금 녹음의 결과이고 아직 듣는 중일 때만 오버레이에 반영한다.
// 전사기는 키를 뗀 뒤 마무리 중에도 결과를 보내고, 이전 녹음의 결과 태스크가 다음 녹음이
// 시작된 뒤 늦게 도착할 수도 있다.

@Test func previewFromCurrentSessionIsAcceptedWhileHolding() {
    #expect(acceptsPreview(from: 3, current: 3, state: .holding(since: t0, route: .frontmost)))
}

@Test func previewFromCurrentSessionIsAcceptedWhileToggled() {
    #expect(acceptsPreview(from: 3, current: 3, state: .toggled(route: .targetApp)))
}

@Test func previewIsDroppedOnceProcessing() {
    // 키를 뗀 뒤 finalize 중에 오는 마지막 결과. 스피너 아래에 텍스트가 떠서는 안 된다.
    #expect(!acceptsPreview(from: 3, current: 3, state: .processing))
}

@Test func previewIsDroppedWhenIdle() {
    #expect(!acceptsPreview(from: 3, current: 3, state: .idle))
}

@Test func previewFromEarlierSessionIsDropped() {
    // 다음 녹음이 이미 시작됐다. 이전 녹음의 늦은 결과가 새 녹음의 미리보기를 덮으면 안 된다.
    #expect(!acceptsPreview(from: 2, current: 3, state: .holding(since: t0, route: .frontmost)))
}

// Esc. 듣는 중에만 녹음을 버린다. 이미 처리 중이면 입력을 되돌릴 수 없으므로 아무 일도 하지 않는다.

@Test func escapeDiscardsOnlyWhileListening() {
    let listening: [DictationState] = [.holding(since: t0, route: .frontmost), .toggled(route: .translate)]
    for state in listening {
        let (next, effect) = cancelRecording(state)
        #expect(next == .processing)
        #expect(effect == .discardCapture)
    }
    for state in [DictationState.idle, .processing] {
        let (next, effect) = cancelRecording(state)
        #expect(next == state)
        #expect(effect == .none)
    }
}
