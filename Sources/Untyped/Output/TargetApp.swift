import AppKit
import ApplicationServices

/// 앱으로 보내기의 대상 앱. bundle ID 하나로 실행 여부·이름·아이콘을 조회하고,
/// 텍스트를 그 앱에 넣은 뒤 원래 앱으로 돌아오는 순서를 담는다.
/// 텍스트가 어디서 왔는지(전사·다듬기)는 모른다. 붙여넣기 자체는 TextInserter에 맡긴다.
enum TargetApp {
    enum SendResult: Equatable, Sendable {
        /// 수신 검증 없이 이벤트 게시를 완료했다.
        case posted
        /// 대상 앱이 실행 중이 아니다. 녹음을 시작한 뒤 사용자가 앱을 종료한 경우.
        case notRunning
        /// 활성화를 요청했지만 시간 안에 키보드 포커스가 넘어오지 않았다. 이때 ⌘V를 보내면
        /// 원래 앱에 들어가므로 삽입하지 않는다.
        case notBroughtToFront
        /// 전송 도중 중단되거나 키 이벤트를 보내지 못했다.
        case failed
    }

    /// 활성화 요청 뒤 대상 앱이 실제로 키 입력을 받기까지 기다리는 상한. frontmost 표시는
    /// 0.2초 안에 바뀌지만 키보드 포커스는 0.2~0.8초 뒤에 넘어오는 것을 실측했다. 시스템이
    /// 바쁠 때를 위해 여유를 둔다.
    static let activationTimeout: Duration = .seconds(2)
    static func runningApplication(bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    /// 알림과 설정 창에 보여줄 이름. 실행 중이면 그 이름, 아니면 디스크의 앱 번들 이름,
    /// 앱이 삭제됐으면 bundle ID 그대로.
    static func displayName(bundleID: String) -> String {
        if let name = runningApplication(bundleID: bundleID)?.localizedName { return name }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    static func icon(bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// 대상 앱을 앞으로 가져와 텍스트를 붙여넣고 원래 앱으로 돌아온다.
    @MainActor
    static func send(
        _ text: String, toAppWithBundleID bundleID: String, pressReturn: Bool,
        onDiagnostic: (String) -> Void = { _ in },
        onEnvironment: (String) -> Void = { _ in }
    ) async -> SendResult {
        guard let target = runningApplication(bundleID: bundleID) else {
            onDiagnostic("게시 전 중단 · 대상 앱이 실행 중이 아님")
            return .notRunning
        }
        // 손쉬운 사용 권한이 없으면 키보드 포커스 확인도 ⌘V도 할 수 없다. 앱을 앞으로 가져온 뒤
        // 상한까지 기다리다 포커스만 옮긴 채 실패하지 않도록 전환 전에 돌려보낸다.
        guard TextInserter.hasAccessibilityPermission else {
            onDiagnostic("게시 전 중단 · 접근성 권한 없음")
            return .notBroughtToFront
        }
        var origin: NSRunningApplication?
        let result = await TextInserter.insert(
            text, pressReturn: pressReturn,
            prepare: {
                // 직렬화 대기 뒤 읽어야 다른 내보내기의 대상 앱을 복귀 대상으로 저장하지 않는다.
                origin = NSWorkspace.shared.frontmostApplication
                if origin != target { _ = target.activate(options: []) }
                return await waitUntilKeyboardFocus(target)
            },
            hasFocus: { keyboardFocusState(pid: target.processIdentifier) },
            onDiagnostic: onDiagnostic, onEnvironment: onEnvironment
        )
        // Return도 대상 앱이 처리할 여유를 둔 뒤 원래 앱으로 돌아간다.
        if result == .posted, pressReturn {
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return .posted }
        }
        // 전송 완료 후 복귀한다. 사용자가 다른 앱으로 옮겼으면 복귀를 강제하지 않는다.
        if result == .posted, hasKeyboardFocus(target),
           let origin, origin != target, !origin.isTerminated {
            _ = origin.activate(options: [])
        }
        if result == .notReady, NSWorkspace.shared.frontmostApplication == target,
           let origin, origin != target, !origin.isTerminated {
            _ = origin.activate(options: [])
        }
        switch result {
        case .posted: return .posted
        case .notReady: return .notBroughtToFront
        default: return .failed
        }
    }

    /// `NSWorkspace.frontmostApplication`은 LaunchServices가 앞 프로세스로 표시하는 순간 바뀌지만,
    /// 그 앱이 실제로 키 입력을 받기까지는 수백 ms가 더 걸린다 — 창이 키 윈도우가 되는 데
    /// 시간이 걸리는 Electron·터미널 앱에서 특히 그렇다. 그 사이에 ⌘V를 보내면 원래 앱에
    /// 들어간다. 접근성 시스템이 보고하는 "키보드 포커스를 가진 앱"은 실제 포커스가 넘어간
    /// 뒤에 바뀌므로, frontmost와 이 값이 모두 대상 앱일 때까지 기다린다.
    @MainActor
    static func waitUntilKeyboardFocus(_ app: NSRunningApplication) async -> Bool {
        let deadline = ContinuousClock.now + activationTimeout
        while ContinuousClock.now < deadline {
            // NSRunningApplication의 시간에 따라 변하는 속성은 메인 런 루프가 한 번 돌아야
            // 갱신된다. sleep이 메인 액터를 놓아주어 그 한 턴이 생긴다.
            if hasKeyboardFocus(app) { return true }
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return false }
        }
        return hasKeyboardFocus(app)
    }

    private static func hasKeyboardFocus(_ app: NSRunningApplication) -> Bool {
        hasKeyboardFocus(pid: app.processIdentifier)
    }

    /// 시스템 전체 AX 조회가 CannotComplete로 실패해도 앱별 AXFocused 증거는 유효할 수 있다.
    static func hasKeyboardFocus(pid: pid_t) -> Bool {
        keyboardFocusState(pid: pid) == true
    }

    /// nil은 AX 조회 실패다. false(실제 포커스 불일치)와 구분해 재확인할 수 있게 한다.
    static func keyboardFocusState(pid: pid_t) -> Bool? {
        readFocus(of: KeyboardRecipient(pid: pid, isPanel: false)).state
    }

    /// 판정에 필요한 값만 순서대로 읽는다. 앞 앱이 다르면 AX를 묻지 않고, 앱별 AXFocused는 시스템 조회가
    /// 실패했을 때만 읽는다.
    static func readFocus(of target: KeyboardRecipient) -> FocusReading {
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var keyboardApp = FocusReading.KeyboardApp.notRead
        var elementIsFocused: Bool?
        if target.isPanel {
            keyboardApp = focusedApplication()
        } else if frontmostPID == target.pid {
            keyboardApp = focusedApplication()
            if case .failed = keyboardApp { elementIsFocused = applicationElementIsFocused(pid: target.pid) }
        }
        return FocusReading(
            target: target, frontmostPID: frontmostPID, keyboardApp: keyboardApp, elementIsFocused: elementIsFocused
        )
    }

    private static func applicationElementIsFocused(pid: pid_t) -> Bool? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &focused) == .success
        else { return nil }
        return focused as? Bool
    }

    /// 시스템 포커스 조회와 앱별 입력 요소의 포커스 증거를 판정한다.
    static func keyboardFocusMatches(
        frontmostPID: pid_t?, targetPID: pid_t, focusedApplicationPID: pid_t?, elementIsFocused: Bool?
    ) -> Bool {
        guard frontmostPID == targetPID else { return false }
        if let focusedApplicationPID { return focusedApplicationPID == targetPID }
        return elementIsFocused == true
    }

    /// 접근성 시스템이 보고하는, 지금 키보드 포커스를 가진 앱. 손쉬운 사용 권한이 없거나 포커스를 가진
    /// 앱이 없으면 failed — 권한이 없으면 ⌘V도 보낼 수 없으므로 여기서 막히는 것이 맞다.
    static func focusedApplication() -> FocusReading.KeyboardApp {
        var value: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        let result = AXUIElementCopyAttributeValue(
            system, kAXFocusedApplicationAttribute as CFString, &value
        )
        guard result == .success, let value else { return .failed(result.rawValue) }
        var pid: pid_t = 0
        let pidResult = AXUIElementGetPid(value as! AXUIElement, &pid)
        guard pidResult == .success else { return .failed(pidResult.rawValue) }
        return .app(pid)
    }
}
