import AppKit

/// Esc를 삼킬지, 녹음을 취소할지 정한다. 순수 상태라 이벤트 탭 없이 검증한다.
struct EscapeTracker: Sendable {
    enum Input { case down(isRepeat: Bool), up }
    struct Decision: Equatable { var consume: Bool; var cancels: Bool }

    static let keyCode: UInt16 = 53
    private var isArmed = false
    /// 삼킨 Esc를 아직 떼지 않았다. 녹음이 끝난 뒤에도 뗄 때까지는 반복 입력을 삼켜야 한다.
    private var isHeld = false

    var needsTap: Bool { isArmed || isHeld }

    mutating func arm() { isArmed = true }
    mutating func disarm() { isArmed = false }
    /// 탭이 꺼진 동안 뗌을 놓쳤을 수 있어 실제 키 상태에 맞춘다.
    mutating func resume(keyIsDown: Bool) { isHeld = isHeld && keyIsDown }

    mutating func handle(_ input: Input, keyCode: UInt16) -> Decision {
        let pass = Decision(consume: false, cancels: false)
        guard keyCode == Self.keyCode else { return pass }
        switch input {
        case .down(let isRepeat):
            if isRepeat { return Decision(consume: isHeld, cancels: false) }
            // 반복이 아닌 눌림이면 앞선 뗌을 놓쳤더라도 새 입력이다.
            isHeld = isArmed
            return Decision(consume: isArmed, cancels: isArmed)
        case .up:
            guard isHeld else { return pass }
            isHeld = false
            return Decision(consume: true, cancels: false)
        }
    }
}

/// 녹음하는 동안에만 Esc를 가로챈다. 앞 앱에 전달하지 않는다 — 터미널의 에이전트는 Esc를 받으면 하던 일을
/// 멈춘다. 단축키를 누른 채 누르므로 함께 눌린 수식키는 따지지 않는다.
@MainActor
final class EscapeMonitor {
    var onCancel: (@MainActor () -> Void)?
    private var tracker = EscapeTracker()
    private var tap: KeyEventTap?

    /// 권한이 없어 탭을 만들지 못하면 취소만 안 될 뿐 녹음은 그대로다.
    func start() {
        tracker.arm()
        guard tap == nil else { return }
        tap = KeyEventTap(events: [.keyDown, .keyUp]) { [weak self] type, event in
            self?.handle(type, event) ?? false
        }
    }

    func stop() {
        tracker.disarm()
        removeTapIfDone()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let input: EscapeTracker.Input
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tap?.enable()
            tracker.resume(keyIsDown: CGEventSource.keyState(.hidSystemState, key: EscapeTracker.keyCode))
            // 콜백 안에서 자기 탭을 없애지 않는다.
            DispatchQueue.main.async { [weak self] in self?.removeTapIfDone() }
            return false
        case .keyDown: input = .down(isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .keyUp: input = .up
        default: return false
        }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let decision = tracker.handle(input, keyCode: code)
        if decision.consume {
            DispatchQueue.main.async { [weak self] in
                if decision.cancels { self?.onCancel?() }
                self?.removeTapIfDone()
            }
        }
        return decision.consume
    }

    private func removeTapIfDone() {
        if !tracker.needsTap { tap = nil }
    }
}
