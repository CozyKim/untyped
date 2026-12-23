import Foundation

/// 받아쓰기 결과가 들어가는 곳. 단축키마다 하나씩 대응한다.
enum InsertDestination: Equatable, Sendable {
    /// 지금 포커스된 앱. 기본 단축키.
    case frontmost
    /// 설정에서 지정한 앱. 앱으로 보내기 단축키.
    case targetApp
}

enum DictationState: Equatable, Sendable {
    case idle
    /// 녹음 중. 어느 키로 시작했는지를 함께 기억해야 그 키만 이 녹음을 끝낼 수 있고,
    /// 끝났을 때 어느 입력 방식과 대상을 사용할지 알 수 있다.
    case holding(since: ContinuousClock.Instant, route: RecordingRoute)
    case toggled(route: RecordingRoute)
    case processing

    /// 마이크가 켜져 있어야 하는 상태인지 — 키를 쥐고 있거나 토글로 녹음이 이어지는 동안.
    /// 마이크 준비는 keyDown 뒤 비동기로 끝나므로, 준비가 끝난 시점에 이 값을 봐야
    /// 그 사이에 키가 올라온 짧은 누름에 뒤늦게 음소거를 걸지 않는다.
    var isListening: Bool {
        switch self {
        case .holding, .toggled: true
        case .idle, .processing: false
        }
    }
}

enum TriggerEvent: Sendable {
    case keyDown
    case keyUp
}

enum Effect: Equatable, Sendable {
    case startCapture
    case changeCaptureIntent
    case discardCapture
    case stopCaptureAndProcess(RecordingRoute)
    case none
}

enum DictationTuning {
    /// 이 시간보다 짧게 눌렀다 떼면 토글 녹음으로 들어간다.
    static let holdThreshold: Duration = .milliseconds(250)
}

/// `route`는 이 이벤트를 보낸 키다. 녹음 중인 route와 다르면 다른 키의
/// 이벤트이므로 무시한다 — 기본 키를 누른 채 앱으로 보내기 키를 떼도 홀드가 끝나지 않는다.
func reduce(
    _ state: DictationState,
    _ event: TriggerEvent,
    from route: RecordingRoute,
    now: ContinuousClock.Instant,
    threshold: Duration,
    promoting: Bool = false,
    promotionAllowed: Bool = true
) -> (DictationState, Effect) {
    switch (state, event) {
    case (.idle, .keyDown):
        return (.holding(since: now, route: route), .startCapture)
    case (.idle, .keyUp):
        return (.idle, .none)
    case (.holding(let start, let active), .keyUp) where active == route:
        if now - start < threshold {
            return (.toggled(route: active), .none)
        }
        return (.processing, .stopCaptureAndProcess(active))
    case (.holding, .keyUp):
        return (state, .none)
    case (.holding(_, let active), .keyDown) where promoting && active != route:
        guard promotionAllowed else { return (.processing, .discardCapture) }
        return (.holding(since: now, route: route), .changeCaptureIntent)
    case (.holding, .keyDown):
        return (state, .none)
    case (.toggled(let active), .keyDown) where active == route:
        return (.processing, .stopCaptureAndProcess(active))
    case (.toggled, .keyDown):
        return (state, .none)
    case (.toggled, .keyUp):
        return (state, .none)
    case (.processing, _):
        return (.processing, .none)
    }
}

/// Esc를 눌렀을 때. 듣는 중이면 녹음을 버린다. 처리가 시작된 뒤에는 되돌릴 수 없어 아무 일도 하지 않는다.
func cancelRecording(_ state: DictationState) -> (DictationState, Effect) {
    state.isListening ? (.processing, .discardCapture) : (state, .none)
}

/// 중간 전사 미리보기를 오버레이에 반영할지. 결과를 낸 녹음(`session`)이 지금 녹음이고 아직 듣는
/// 중일 때만이다. 전사기는 키를 뗀 뒤 마무리 중에도 결과를 보내고, 이전 녹음의 결과가 다음 녹음이
/// 시작된 뒤 늦게 도착할 수도 있다 — 둘 다 스피너나 새 녹음의 미리보기 위에 떠서는 안 된다.
func acceptsPreview(from session: Int, current: Int, state: DictationState) -> Bool {
    session == current && state.isListening
}
