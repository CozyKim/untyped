import AppKit
import ApplicationServices

/// 일반 삽입은 키 이벤트 게시를 완료로 처리한다. 명시적인 부분 치환만 기대 결과를 확인한다.
enum TextInserter {
    enum Result: Equatable, Sendable {
        case posted
        /// 명시적인 부분 치환의 결과를 입력창에서 확인했다.
        case inserted
        case unconfirmed
        case notReady
        case clipboardChanged
        case writeFailed
        case eventFailed
        case cancelled
    }

    static let focusTimeout: Duration = .seconds(3)
    /// 수신 검증이 아닌 이벤트 처리 여유. 다음 전송이 클립보드를 즉시 덮어쓰지 않게 한다.
    static let pasteSettleDelay: Duration = .milliseconds(200)
    /// 공백만 다르게 들어간 글을 받아들이기 전에 정확한 값을 기다리는 시간.
    private static let alteredTextGrace: Duration = .milliseconds(300)
    @MainActor private static var busy = false

    static var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    static func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @MainActor
    @discardableResult
    static func insert(
        _ text: String, pressReturn: Bool = false,
        /// 녹음을 시작할 때 키보드를 쥔 앱. 떠 있는 패널에는 이것과 같을 때만 넣는다.
        startedWith: KeyboardRecipient? = nil,
        prepare: () async -> Bool = { true },
        hasFocus: (() -> Bool?)? = nil,
        onDiagnostic: (String) -> Void = { _ in },
        /// 결과가 정해질 때 한 번, 판정에 쓴 포커스 값을 로그 한 줄로 준다. 권한이 없으면 부르지 않는다.
        onEnvironment: (String) -> Void = { _ in }
    ) async -> Result {
        guard hasAccessibilityPermission else {
            onDiagnostic("게시 전 중단 · 접근성 권한 없음")
            return .notReady
        }
        var recipient: KeyboardRecipient?
        var frontmost: NSRunningApplication?
        var focused: AXUIElement?
        var focusFailure: String?
        var focusedKind: String?
        // 마지막 판정에 쓴 값. 키보드 포커스를 묻기 전에 거부했으면 nil이고, 그때는 기록할 때 읽는다.
        var reading: FocusReading?
        var keyboard: KeyboardCondition?
        return await insert(
            text, into: .general,
            prepare: {
                guard await prepare() else { return false }
                frontmost = NSWorkspace.shared.frontmostApplication
                guard let current = KeyboardRecipient.current() else { return false }
                guard current.isAllowed(startedWith: startedWith) else {
                    focusFailure = "녹음을 시작할 때와 다른 패널이 키보드를 쥠"
                    return false
                }
                recipient = current
                focused = focusedElement(pid: current.pid)
                focusedKind = focused.flatMap(FocusReading.kind(of:))
                return true
            },
            hasFocus: {
                reading = nil
                guard let recipient else { return false }
                guard NSWorkspace.shared.frontmostApplication == frontmost else {
                    focusFailure = "앞 앱 변경"
                    return false
                }
                if let focused {
                    guard let current = focusedElement(pid: recipient.pid) else {
                        focusFailure = "현재 입력 요소 조회 실패"
                        return nil
                    }
                    guard CFEqual(focused, current) else {
                        focusFailure = "입력 요소 변경"
                        return false
                    }
                }
                let current = TargetApp.readFocus(of: recipient)
                reading = current
                let state = current.state
                guard state == true else {
                    focusFailure = state == nil ? "키보드 포커스 조회 실패" : "키보드 포커스 변경"
                    return state
                }
                if let hasFocus {
                    let additional = hasFocus()
                    guard additional == true else {
                        focusFailure = additional == nil ? "대상 앱 포커스 조회 실패" : "대상 앱 포커스 조건 불일치"
                        return additional
                    }
                }
                focusFailure = nil
                return true
            },
            onDiagnostic: { message in
                onDiagnostic(message + (focusFailure.map { " · " + $0 } ?? ""))
                if let final = reading ?? recipient.map(TargetApp.readFocus(of:)) {
                    onEnvironment(final.line(targetElement: focusedKind, keyboard: keyboard ?? .current()))
                } else if let line = FocusReading.currentLine() {
                    onEnvironment(line)
                }
            },
            paste: {
                // 보낸 ⌘V가 상태에 섞이기 전에 읽는다.
                keyboard = .current()
                return postKey(vKeyV, flags: .maskCommand)
            },
            submit: pressReturn ? { postKey(vKeyReturn) } : nil
        )
    }

    /// 일반 삽입은 게시 전 실패에만 원래 클립보드를 복원하고 게시 뒤에는 새 문자열을 남긴다.
    /// expectedReplacement가 있는 수정만 앱이 붙여넣기를 끝낸 것을 확인한 뒤 복원한다. 자동 재전송은 없다.
    @MainActor
    @discardableResult
    static func insert(
        _ text: String, into pasteboard: NSPasteboard,
        timeout: Duration = focusTimeout,
        settleDelay: Duration = pasteSettleDelay,
        expectedReplacement: (before: String, after: String)? = nil,
        prepare: () async -> Bool = { true },
        hasFocus: () -> Bool? = { true },
        targetValue: () -> String? = { nil },
        onDiagnostic: (String) -> Void = { _ in },
        paste: () -> Bool,
        submit: (() -> Bool)? = nil
    ) async -> Result {
        var posted = false
        func report(_ result: Result, detail: String? = nil) -> Result {
            let summary: String
            switch result {
            case .posted: summary = "전송 완료"
            case .inserted: summary = "부분 수정 확인"
            case .unconfirmed: summary = "부분 수정 결과 확인 안 됨"
            case .notReady: summary = "게시 전 중단 · 텍스트 또는 활성화·포커스 확인 실패"
            case .clipboardChanged: summary = "클립보드 소유권 변경"
            case .writeFailed: summary = "클립보드 읽기·쓰기 검증 실패"
            case .eventFailed: summary = "키 이벤트 전송 실패"
            case .cancelled: summary = "취소됨"
            }
            onDiagnostic((detail ?? summary) + (posted ? " · ⌘V 게시 후" : " · ⌘V 게시 전"))
            return result
        }
        // 포커스 조회 실패만 잠시 기다린다. 다른 앱이 명시적으로 확인되면 즉시 중단한다.
        func waitForFocus(until deadline: ContinuousClock.Instant) async -> Bool? {
            while !Task.isCancelled {
                if let state = hasFocus() { return state }
                guard ContinuousClock.now < deadline else { return nil }
                do { try await Task.sleep(for: .milliseconds(10)) }
                catch { return nil }
            }
            return nil
        }
        guard !text.isEmpty || expectedReplacement != nil else { return report(.notReady) }
        while busy {
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return report(.cancelled) }
        }
        guard !Task.isCancelled else { return report(.cancelled) }
        busy = true
        defer { busy = false }
        guard await prepare() else { return report(.notReady) }
        let preparationDeadline = ContinuousClock.now + timeout
        guard await waitForFocus(until: preparationDeadline) == true else {
            return report(Task.isCancelled ? .cancelled : .notReady)
        }
        guard !Task.isCancelled else { return report(.cancelled) }

        // 게시 전 중단 때 손실 없이 돌려놓을 수 있도록 모든 표현을 읽어 둔다.
        let originalCount = pasteboard.changeCount
        var savedItems: [NSPasteboardItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            let saved = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), saved.setData(data, forType: type) else {
                    return report(.writeFailed)
                }
            }
            savedItems.append(saved)
        }
        guard await waitForFocus(until: preparationDeadline) == true else {
            return report(Task.isCancelled ? .cancelled : .notReady)
        }
        guard pasteboard.changeCount == originalCount else { return report(.clipboardChanged) }

        let ownedCount = pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        guard pasteboard.changeCount == ownedCount else { return report(.clipboardChanged) }
        guard wrote, pasteboard.string(forType: .string) == text else {
            restore(savedItems, to: pasteboard, ifOwned: ownedCount)
            return report(.writeFailed)
        }
        guard await waitForFocus(until: preparationDeadline) == true else {
            restore(savedItems, to: pasteboard, ifOwned: ownedCount)
            return report(Task.isCancelled ? .cancelled : .notReady)
        }
        guard pasteboard.changeCount == ownedCount else { return report(.clipboardChanged) }
        if let expectedReplacement, !exactlyMatches(targetValue(), expectedReplacement.before) {
            restore(savedItems, to: pasteboard, ifOwned: ownedCount)
            return report(.notReady)
        }
        guard paste() else {
            restore(savedItems, to: pasteboard, ifOwned: ownedCount)
            return report(.eventFailed)
        }
        posted = true

        // 부분 수정은 다음 패치의 UTF-16 범위와 클립보드 복원에 정확한 결과가 필요하다.
        // 이 분기는 expectedReplacement를 명시한 편집 경로에서만 실행한다.
        if let expectedReplacement {
            // 결과가 기대와 달라도 앱이 클립보드를 더 읽지 않으면 돌려놓는다. 삭제는 Backspace만 보냈고, 입력값이
            // 달라졌으면 붙여넣기는 이미 처리됐다. 입력값이 그대로면 ⌘V가 늦게 처리될 수 있어 새 문자열을 남긴다.
            defer {
                let value = targetValue()
                if text.isEmpty || (value != nil && !exactlyMatches(value, expectedReplacement.before)) {
                    restore(savedItems, to: pasteboard, ifOwned: ownedCount)
                }
            }
            let deadline = ContinuousClock.now + timeout
            var alteredSince: ContinuousClock.Instant?
            while true {
                guard !Task.isCancelled else { return report(.cancelled) }
                let focus = hasFocus()
                guard focus != false else { return report(.unconfirmed, detail: "부분 수정 중 포커스 변경") }
                guard pasteboard.changeCount == ownedCount else { return report(.clipboardChanged) }
                if focus == true, exactlyMatches(targetValue(), expectedReplacement.after), hasFocus() == true {
                    guard pasteboard.changeCount == ownedCount else { return report(.clipboardChanged) }
                    restore(savedItems, to: pasteboard, ifOwned: ownedCount)
                    return report(.inserted)
                }
                // 문단 편집기나 한 줄 입력창은 붙여넣은 줄바꿈을 다르게 바꾼다. 정확한 값이 늦게 보고될 수 있어 잠시 더
                // 본다. 바꾸기 전 값과 같으면 아직 붙여넣지 않은 것이다.
                if focus == true, let value = targetValue(), !exactlyMatches(value, expectedReplacement.before),
                   matchesIgnoringWhitespace(value, expectedReplacement.after) {
                    let since = alteredSince ?? .now
                    alteredSince = since
                    if ContinuousClock.now - since >= alteredTextGrace {
                        restore(savedItems, to: pasteboard, ifOwned: ownedCount)
                        return report(.inserted)
                    }
                } else {
                    alteredSince = nil
                }
                guard ContinuousClock.now < deadline else { return report(.unconfirmed) }
                do { try await Task.sleep(for: .milliseconds(10)) }
                catch { return report(.cancelled) }
            }
        }

        // ⌘V와 Return의 순서 및 대상 앱 복귀를 위한 여유만 둔다. AXValue는 읽지 않는다.
        do { try await Task.sleep(for: settleDelay) }
        catch { return report(.cancelled) }
        guard !Task.isCancelled else { return report(.cancelled) }
        guard pasteboard.changeCount == ownedCount else { return report(.clipboardChanged) }
        if let submit {
            guard hasFocus() == true else {
                return report(.eventFailed, detail: "붙여넣기 전송됨 · 포커스 확인 실패로 Return 생략")
            }
            guard submit() else {
                return report(.eventFailed, detail: "붙여넣기 전송됨 · Return 키 이벤트 전송 실패")
            }
        }
        return report(.posted)
    }

    static func exactlyMatches(_ actual: String?, _ expected: String) -> Bool {
        guard let actual else { return false }
        return actual.utf16.elementsEqual(expected.utf16)
    }

    /// 공백과 줄바꿈의 종류나 개수만 다른지.
    static func matchesIgnoringWhitespace(_ actual: String?, _ expected: String) -> Bool {
        guard let actual else { return false }
        return actual.filter { !$0.isWhitespace } == expected.filter { !$0.isWhitespace }
    }

    static func postReplacement(deleting: Bool) -> Bool {
        deleting ? postKey(51) : postKey(vKeyV, flags: .maskCommand)
    }

    static func isTransientInput(role: String?, domClasses: [String]) -> Bool {
        role == kAXTextFieldRole && domClasses.contains("xterm-helper-textarea")
    }

    @MainActor
    private static func restore(_ items: [NSPasteboardItem], to board: NSPasteboard, ifOwned count: Int) {
        guard board.changeCount == count else { return }
        board.clearContents()
        if !items.isEmpty { board.writeObjects(items) }
    }

    private static let vKeyV: CGKeyCode = 9
    private static let vKeyReturn: CGKeyCode = 36

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags = []) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// 입력값의 수신 검증과 별개로, 처음 선택한 입력창에 보내는지는 확인한다.
    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var element: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &element) == .success,
              let element else { return nil }
        let focused = element as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.1)
        return focused
    }
}
