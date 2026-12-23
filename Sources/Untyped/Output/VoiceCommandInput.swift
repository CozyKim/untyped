import AppKit
import ApplicationServices

/// 녹음 시작 시 고정한 입력 요소. 최종 검사와 쓰기 사이에는 await가 없다.
@MainActor
struct VoiceCommandInput {
    enum Result: Equatable {
        case completed, changed, unavailable, unconfirmed, cancelled

        var notice: String {
            switch self {
            case .completed: "명령 처리 완료"
            case .changed: "입력창 또는 내용이 바뀜 — 명령 중단"
            case .unavailable: "이 입력창에서는 명령을 처리할 수 없음"
            case .unconfirmed: "수정이 일부만 적용됐을 수 있음 — 입력창을 확인하세요"
            case .cancelled: "명령 취소됨"
            }
        }
    }

    let text: String?
    let isCurrent: () -> Bool
    let read: () -> String?
    let writeRange: (NSRange, String, String) async -> Result
    let postReturn: () -> Bool
    var failureReason: () -> String? = { nil }
    /// 키를 누른 순간 선택한 범위와 앱이 알려 준 선택 문자열. 선택이 없거나 앱이 알려 주지 않으면 nil이다.
    /// 범위가 글과 맞는지는 VoiceSelection이 검사한다.
    var selection: (range: NSRange, text: String?)? = nil
    /// 화면에서 선택된 자리에 붙여넣는다. 두 번째 값은 바뀐 뒤의 입력창 전체다.
    var writeSelection: (String, String) async -> Result = { _, _ in .unavailable }

    /// Electron 등은 선택을 적용한 뒤 AX 캐시가 늦게 갱신될 수 있다.
    static func waitForSelection(
        timeout: Duration = .milliseconds(500), isCurrent: () -> Bool,
        hasExpectedText: () -> Bool, matchesSelection: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            guard isCurrent(), hasExpectedText() else { return false }
            if matchesSelection() { return isCurrent() && hasExpectedText() }
            guard ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return false }
        }
        return false
    }

    func apply(_ plan: VoiceEditPlan) async -> Result {
        guard !Task.isCancelled else { return .cancelled }
        guard isCurrent() else { return .changed }
        guard let text else { return .unavailable }
        guard TextInserter.exactlyMatches(plan.original, text), TextInserter.exactlyMatches(read(), text), isCurrent() else { return .changed }
        if let selection = plan.selection, let patch = plan.patches.first {
            let result = await writeSelection(selection.leading + patch.replacement + selection.trailing, plan.result)
            guard result == .completed else { return result }
            return isCurrent() && TextInserter.matchesIgnoringWhitespace(read(), plan.result) ? .completed : .unconfirmed
        }
        var expected = text
        var applied = false
        for (index, patch) in plan.patches.enumerated() {
            guard !Task.isCancelled else { return applied ? .unconfirmed : .cancelled }
            guard isCurrent(), TextInserter.exactlyMatches(read(), expected) else { return applied ? .unconfirmed : .changed }
            let result = await writeRange(patch.range, patch.replacement, expected)
            guard result == .completed else { return applied ? .unconfirmed : result }
            applied = true
            expected = (expected as NSString).replacingCharacters(in: patch.range, with: patch.replacement)
            // 뒤에 수정이 더 있으면 위치가 밀리지 않도록 정확히 같아야 한다.
            let value = read()
            let isLast = index == plan.patches.count - 1
            guard isCurrent(), TextInserter.exactlyMatches(value, expected)
                || (isLast && TextInserter.matchesIgnoringWhitespace(value, expected)) else { return .unconfirmed }
        }
        return .completed
    }

    func submit() -> Result {
        guard !Task.isCancelled else { return .cancelled }
        guard isCurrent() else { return .changed }
        // 읽을 수 있는 입력창은 전사 대기 중 다른 내용으로 바뀐 경우에도 전송하지 않는다.
        if let text, !TextInserter.exactlyMatches(read(), text) { return .changed }
        guard isCurrent() else { return .changed }
        return postReturn() ? .completed : .unavailable
    }

    /// 버튼이나 웹페이지도 원래 포커스의 기준으로 보존한다. 텍스트 접근은 하지 않는다.
    static func captureFocus() -> (() -> Bool)? {
        guard TextInserter.hasAccessibilityPermission,
              let recipient = KeyboardRecipient.current(),
              let element = focusedElement(pid: recipient.pid) else { return nil }
        return { matchesFocus(recipient, element: element) }
    }

    private static func matchesFocus(_ recipient: KeyboardRecipient, element: AXUIElement) -> Bool {
        guard TargetApp.readFocus(of: recipient).state == true,
              let current = focusedElement(pid: recipient.pid) else { return false }
        return CFEqual(element, current)
    }

    /// pid를 주면 곧 앞으로 가져올 앱의 입력창을, 안 주면 지금 키보드를 받는 입력창을 고정한다.
    /// 선택은 AI 수정 키만 쓰므로 필요할 때만 읽는다. 앱이 느리면 조회마다 최대 0.1초가 걸린다.
    static func capture(pid: pid_t? = nil, readsSelection: Bool = false) -> Self? {
        guard TextInserter.hasAccessibilityPermission,
              let recipient = pid.map({ KeyboardRecipient(pid: $0, isPanel: false) }) ?? KeyboardRecipient.current(),
              let element = focusedElement(pid: recipient.pid)
        else { return nil }
        let role = attribute(element, kAXRoleAttribute) as? String
        // 보안 입력창 및 임의의 버튼/웹 영역에는 Return도 보내지 않는다.
        guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role ?? ""),
              attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole
        else { return nil }
        let transient = TextInserter.isTransientInput(
            role: role, domClasses: attribute(element, "AXDOMClassList") as? [String] ?? []
        )
        func value() -> String? { attribute(element, kAXValueAttribute) as? String }
        var diagnostic: String?
        let text = transient ? nil : value()
        let picked = readsSelection && text != nil ? currentSelection(element) : nil
        var stage = ""
        /// 이 입력창이 위치를 셀 때 줄바꿈을 빼는지. 한 번 알아내면 다음 수정부터 그쪽을 먼저 선택한다.
        var skipsLineBreaks = false

        /// 선택을 확인하고 붙여넣은 뒤 결과를 확인한다. 선택할 수 없는 입력창은 고칠 수도 없다고 본다.
        func write(
            _ replacement: String, before: String, after: String, name: String,
            select: () async -> Bool, isSelected: () -> Bool
        ) async -> Result {
            guard !transient else { return .unavailable }
            var posted = false
            stage = "범위 선택 전"
            let result = await TextInserter.insert(
                replacement, into: .general,
                expectedReplacement: (before: before, after: after),
                prepare: {
                    var settable = DarwinBoolean(false)
                    let capability = AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable)
                    stage = "선택 지원 \(capability.rawValue)/\(settable.boolValue)"
                    guard capability == .success, settable.boolValue, TextInserter.exactlyMatches(value(), before),
                          matchesFocus(recipient, element: element) else { return false }
                    return await select()
                },
                hasFocus: {
                    guard matchesFocus(recipient, element: element) else { stage = "선택 뒤 포커스 불일치"; return false }
                    if posted { return true }
                    guard TextInserter.exactlyMatches(value(), before) else { stage = "선택 뒤 본문 변경"; return false }
                    guard isSelected() else { stage = "선택 뒤 범위 변경"; return false }
                    return true
                },
                targetValue: { value() },
                onDiagnostic: { diagnostic = "\(name) · \($0) · \(stage)" },
                paste: {
                    stage = "붙여넣기 직전 검사"
                    guard matchesFocus(recipient, element: element), TextInserter.exactlyMatches(value(), before),
                          isSelected() else { return false }
                    posted = TextInserter.postReplacement(deleting: replacement.isEmpty)
                    stage = "키 게시 \(posted)"
                    return posted
                }
            )
            switch result {
            case .inserted: return .completed
            case .notReady, .writeFailed, .eventFailed: return .unavailable
            case .cancelled: return posted ? .unconfirmed : .cancelled
            case .unconfirmed, .posted, .clipboardChanged: return .unconfirmed
            }
        }
        return Self(
            text: text,
            isCurrent: { matchesFocus(recipient, element: element) },
            read: { transient ? nil : value() },
            writeRange: { range, replacement, expected in
                let target = target(range, replacement: replacement, in: expected)
                var chosen: NSRange?
                return await write(
                    target.replacement, before: expected,
                    after: (expected as NSString).replacingCharacters(in: range, with: replacement), name: "부분 수정",
                    select: {
                        for candidate in skipsLineBreaks ? target.candidates.reversed() : target.candidates {
                            var selection = CFRange(location: candidate.location, length: candidate.length)
                            guard let selectionValue = AXValueCreate(.cfRange, &selection) else { return false }
                            let changed = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, selectionValue)
                            stage = "선택 설정 \(changed.rawValue) · 요청 \(candidate.location),\(candidate.length)"
                            guard changed == .success else { return false }
                            let startedAt = ContinuousClock.now
                            let ready = await waitForSelection(
                                isCurrent: { matchesFocus(recipient, element: element) },
                                hasExpectedText: { TextInserter.exactlyMatches(value(), expected) },
                                matchesSelection: { selectionMatches(element, range: candidate, text: target.text) }
                            )
                            stage = "선택 확인 \(ready) · \((ContinuousClock.now - startedAt).tenths)초"
                            if ready {
                                chosen = candidate
                                skipsLineBreaks = candidate != target.candidates[0]
                                return true
                            }
                        }
                        return false
                    },
                    isSelected: { chosen.map { selectionMatches(element, range: $0, text: target.text) } ?? false }
                )
            },
            postReturn: {
                let source = CGEventSource(stateID: .combinedSessionState)
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false)
                else { return false }
                down.flags = []; up.flags = []
                down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
                return true
            },
            failureReason: { diagnostic },
            selection: picked,
            writeSelection: { replacement, after in
                guard let text, let picked else { return .unavailable }
                // 위치를 다시 지정하면 Chromium에서 어긋난다. 키를 누를 때의 선택이 그대로인지만 확인한다.
                let isSelected = {
                    guard let now = currentSelection(element) else { return false }
                    return now.text == picked.text && (now.range == picked.range || picked.range.location == NSNotFound)
                }
                return await write(
                    replacement, before: text, after: after, name: "선택한 글 수정",
                    select: { stage = "선택 유지 \(isSelected())"; return isSelected() }, isSelected: isSelected
                )
            }
        )
    }

    /// 접근성 조회 결과. absent는 앱이 그 값이 없다고 답한 것이고, failed는 답을 받지 못한 것이다.
    enum Read<Value> { case value(Value), absent, failed }

    /// 읽지 못한 선택을 없는 것으로 보면 지시가 입력창 전체에 적용된다. 위치를 모르면 NSNotFound로 두고, 글도 모르면
    /// VoiceSelection이 거부한다.
    static func selection(range: Read<NSRange>, text: Read<String>) -> (range: NSRange, text: String?)? {
        let unreadable = NSRange(location: NSNotFound, length: 0)
        switch (range, text) {
        case (.value(let range), _) where range.length <= 0: return nil
        case (.value(let range), .value(let text)): return (range, text)
        case (.value(let range), _): return (range, nil)
        case (_, .value(let text)): return text.isEmpty ? nil : (unreadable, text)
        case (.absent, .absent): return nil
        default: return (unreadable, nil)
        }
    }

    private static func currentSelection(_ element: AXUIElement) -> (range: NSRange, text: String?)? {
        let text: Read<String> = switch read(element, kAXSelectedTextAttribute) {
        case .value(let value): (value as? String).map { .value($0) } ?? .failed
        case .absent: .absent
        case .failed: .failed
        }
        return selection(range: selectedRange(element), text: text)
    }

    /// 부분 수정에서 선택할 곳.
    struct Target: Equatable {
        let text: String
        let replacement: String
        /// 차례로 선택해 보고 잡힌 글이 text인 쪽을 쓴다.
        let candidates: [NSRange]
    }

    /// Chromium 편집기는 위치를 셀 때 줄바꿈을 빼먹어, 그대로 선택하면 뒤쪽의 다른 글자를 바꾼다. 앞에 줄바꿈이
    /// 있으면 두 가지 위치를 모두 후보로 둔다. 글자를 넣기만 하는 수정은 선택된 글로 확인할 수 없으므로 옆 글자까지 함께
    /// 바꾼다.
    static func target(_ range: NSRange, replacement: String, in text: String) -> Target {
        let source = text as NSString
        func breaks(_ part: NSRange) -> Int {
            source.substring(with: part).reduce(0) { $0 + ($1.isNewline ? $1.utf16.count : 0) }
        }
        guard breaks(NSRange(location: 0, length: NSMaxRange(range))) > 0 else {
            return Target(text: source.substring(with: range), replacement: replacement, candidates: [range])
        }
        var range = range
        var replacement = replacement
        if range.length == 0 {
            let previous = source.rangeOfComposedCharacterSequence(at: range.location - 1)
            if breaks(previous) == 0 {
                range = previous
                replacement = source.substring(with: previous) + replacement
            } else if range.location < source.length {
                let next = source.rangeOfComposedCharacterSequence(at: range.location)
                if breaks(next) == 0 {
                    range = next
                    replacement += source.substring(with: next)
                }
            }
        }
        let skipping = NSRange(
            location: range.location - breaks(NSRange(location: 0, length: range.location)),
            length: range.length - breaks(range)
        )
        // 고를 글이 있는데 길이가 0이면 Backspace가 앞 글자를 지운다.
        let isUsable = skipping != range && (skipping.length > 0 || range.length == 0)
        return Target(
            text: source.substring(with: range), replacement: replacement,
            candidates: isUsable ? [range, skipping] : [range]
        )
    }

    /// 문단 사이의 줄바꿈 개수는 전체 값과 선택 문자열에서 다를 수 있다. 그 밖에는 정확히 같아야 한다.
    static func isExpected(_ expected: String, selected: String) -> Bool {
        TextInserter.exactlyMatches(selected, expected)
            || (expected.contains(where: \.isNewline) && TextInserter.matchesIgnoringWhitespace(selected, expected))
    }

    private static func selectionMatches(_ element: AXUIElement, range: NSRange, text: String) -> Bool {
        guard case .value(range) = selectedRange(element) else { return false }
        // 선택된 글을 알려 주지 않는 앱에서는 위치만 확인한다.
        guard case .value(let value) = read(element, kAXSelectedTextAttribute), let selected = value as? String,
              !selected.isEmpty else { return true }
        return isExpected(text, selected: selected)
    }

    private static func selectedRange(_ element: AXUIElement) -> Read<NSRange> {
        switch read(element, kAXSelectedTextRangeAttribute) {
        case .absent: return .absent
        case .failed: return .failed
        case .value(let value):
            var selected = CFRange()
            guard CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cfRange, &selected) else { return .failed }
            return .value(NSRange(location: selected.location, length: selected.length))
        }
    }

    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let value = attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.1)
        return element
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        if case .value(let value) = read(element, key) { value } else { nil }
    }

    private static func read(_ element: AXUIElement, _ key: String) -> Read<CFTypeRef> {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, key as CFString, &value) {
        case .success: return value.map { .value($0) } ?? .absent
        case .noValue, .attributeUnsupported, .notImplemented: return .absent
        default: return .failed
        }
    }
}
