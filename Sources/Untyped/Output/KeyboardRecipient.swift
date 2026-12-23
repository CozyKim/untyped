import AppKit

/// 지금 키 입력을 받는 앱. 보통은 앞 앱이지만, 다른 앱의 떠 있는 패널은 앞 앱을 바꾸지 않고 키보드만 가져간다.
/// ⌘V와 Return은 키보드를 쥔 쪽으로 가므로 붙여넣기, 음성 명령, 앱별 말투가 모두 이 앱을 기준으로 삼는다.
struct KeyboardRecipient: Equatable, Sendable {
    let pid: pid_t
    /// 앞 앱이 아닌 앱이 떠 있는 패널로 키보드를 쥐고 있는지.
    let isPanel: Bool

    static func current() -> Self? {
        resolve(
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            keyboardApp: TargetApp.focusedApplication()
        )
    }

    static func resolve(frontmostPID: pid_t?, keyboardApp: FocusReading.KeyboardApp) -> Self? {
        if case .app(let pid) = keyboardApp, pid != frontmostPID { return Self(pid: pid, isPanel: true) }
        return frontmostPID.map { Self(pid: $0, isPanel: false) }
    }

    /// 다듬는 사이에 뜬 다른 패널에 말한 내용이 들어가지 않도록, 패널에는 녹음을 시작할 때와 같을 때만 넣는다.
    func isAllowed(startedWith start: Self?) -> Bool { !isPanel || self == start }

    var bundleID: String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }
}
