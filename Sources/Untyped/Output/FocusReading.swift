import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// 키보드 포커스 판정에 쓴 값. 판정(state)과 로그(line)가 같은 값을 보므로 로그만 읽고도 왜 거부했는지 가릴 수 있다.
/// 앱 ID와 요소 종류만 담는다. 입력 내용과 창 제목은 읽지 않는다.
struct FocusReading: Equatable, Sendable {
    enum KeyboardApp: Equatable, Sendable {
        /// 앞 앱이 이미 달라 묻지 않았다.
        case notRead
        /// 떠 있는 패널은 앞 앱을 바꾸지 않고 키보드만 가져가므로 앞 앱과 다를 수 있다.
        case app(pid_t)
        /// AXError 번호.
        case failed(Int32)
    }

    let target: KeyboardRecipient
    let frontmostPID: pid_t?
    let keyboardApp: KeyboardApp
    /// 시스템 조회가 실패했을 때만 대신 읽는 앱별 AXFocused. 읽지 못했으면 nil이다.
    let elementIsFocused: Bool?

    /// nil은 AX 조회 실패다. false(실제 포커스 불일치)와 구분해 재확인할 수 있게 한다.
    var state: Bool? {
        guard target.isPanel || frontmostPID == target.pid else { return false }
        switch keyboardApp {
        case .notRead: return nil
        // 다른 앱이라는 명시적인 증거는 폴백으로 무시하지 않는다.
        case .app(let pid): return pid == target.pid
        case .failed:
            // 앱별 AXFocused는 앞 앱이 아닌 앱이 키보드를 쥐었다는 증거가 되지 못한다.
            guard !target.isPanel, let elementIsFocused else { return nil }
            return TargetApp.keyboardFocusMatches(
                frontmostPID: frontmostPID, targetPID: target.pid, focusedApplicationPID: nil,
                elementIsFocused: elementIsFocused
            )
        }
    }

    /// 로그 한 줄. 수식키와 보안 입력은 평소에 없는 상태라 있을 때만 적는다.
    func line(
        targetElement: String?, keyboardElement: String?,
        heldModifiers: ShortcutModifiers = [], secureInput: Bool = false,
        name: (pid_t) -> String
    ) -> String {
        var parts = ["앞 앱 \(frontmostPID.map(name) ?? "없음")"]
        let panelHasKeyboard = target.isPanel && keyboardApp == .app(target.pid)
        if frontmostPID != target.pid, !panelHasKeyboard { parts.append("보내려던 앱 \(name(target.pid))") }
        switch keyboardApp {
        case .notRead: break
        case .app(frontmostPID): parts.append("키보드 같은 앱")
        case .app(let pid) where panelHasKeyboard: parts.append("키보드 \(name(pid))(패널)")
        case .app(let pid): parts.append("키보드 \(name(pid))" + (keyboardElement.map { "(\($0))" } ?? ""))
        case .failed(let code):
            parts.append("키보드 앱 조회 실패(\(code))")
            parts.append("AXFocused \(elementIsFocused.map(String.init) ?? "읽기 실패")")
        }
        parts.append("요소 \(targetElement ?? "읽기 실패")")
        if !heldModifiers.isEmpty { parts.append("눌린 키 \(heldModifiers.displayName)") }
        if secureInput { parts.append("보안 입력 켜짐") }
        return parts.joined(separator: " · ")
    }
}

/// 붙여넣는 순간의 키보드 상태. 단축키가 수식키라 아직 눌려 있으면 ⌘V가 다른 단축키로 읽힐 수 있다.
struct KeyboardCondition: Sendable {
    let heldModifiers: ShortcutModifiers
    let secureInput: Bool

    static func current() -> Self {
        Self(
            heldModifiers: ShortcutModifiers(rawValue: UInt(CGEventSource.flagsState(.hidSystemState).rawValue))
                .intersection(.supportedMask),
            secureInput: IsSecureEventInputEnabled()
        )
    }
}

extension FocusReading {
    /// 지금 앞 앱을 기준으로 읽은 로그 한 줄. 앞 앱이 없으면 nil이다.
    static func currentLine() -> String? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return TargetApp.readFocus(of: KeyboardRecipient(pid: pid, isPanel: false))
            .line(targetElement: focusedElementKind(pid: pid))
    }

    func line(targetElement: String?, keyboard: KeyboardCondition = .current()) -> String {
        var keyboardElement: String?
        if case .app(let pid) = keyboardApp, pid != frontmostPID, pid != target.pid {
            keyboardElement = Self.focusedElementKind(pid: pid)
        }
        return line(
            targetElement: targetElement, keyboardElement: keyboardElement,
            heldModifiers: keyboard.heldModifiers, secureInput: keyboard.secureInput, name: Self.appName
        )
    }

    /// 요소의 역할과 하위 역할("AXTextField/AXSecureTextField"). 값과 제목은 읽지 않는다.
    static func kind(of element: AXUIElement) -> String? {
        guard let role = string(element, kAXRoleAttribute) else { return nil }
        return role + (string(element, kAXSubroleAttribute).map { "/\($0)" } ?? "")
    }

    private static func focusedElementKind(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.1)
        return kind(of: element)
    }

    private static func string(_ element: AXUIElement, _ key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func appName(_ pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
    }
}
