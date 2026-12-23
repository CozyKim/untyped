import Foundation
import Testing
@testable import Untyped

private func appName(_ pid: pid_t) -> String { [42: "dev.herdr.app", 43: "at.studio.AsideBrowser"][pid] ?? "pid \(pid)" }

@Suite("포커스 판정 근거")
struct FocusReadingTests {
    @Test("앞 앱과 키보드를 쥔 앱이 다르면 거부하고 두 앱을 모두 적는다")
    func floatingPanelHoldsKeyboard() {
        // 떠 있는 패널은 앞 앱을 바꾸지 않고 키보드만 가져간다. 2026-12-22 실패 3건의 상황이다.
        let reading = FocusReading(target: .init(pid: 42, isPanel: false), frontmostPID: 42, keyboardApp: .app(43), elementIsFocused: nil)
        #expect(reading.state == false)
        #expect(reading.line(targetElement: "AXWindow", keyboardElement: "AXTextArea", name: appName)
            == "앞 앱 dev.herdr.app · 키보드 at.studio.AsideBrowser(AXTextArea) · 요소 AXWindow")
    }

    @Test("같은 앱이 키보드를 쥐었으면 통과하고 요소 종류를 적는다")
    func matchingApp() {
        let reading = FocusReading(target: .init(pid: 42, isPanel: false), frontmostPID: 42, keyboardApp: .app(42), elementIsFocused: nil)
        #expect(reading.state == true)
        #expect(reading.line(targetElement: "AXTextArea", keyboardElement: nil, name: appName)
            == "앞 앱 dev.herdr.app · 키보드 같은 앱 · 요소 AXTextArea")
    }

    @Test("앞 앱이 바뀌었으면 보내려던 앱을 함께 적는다")
    func frontmostChanged() {
        let reading = FocusReading(target: .init(pid: 42, isPanel: false), frontmostPID: 43, keyboardApp: .notRead, elementIsFocused: nil)
        #expect(reading.state == false)
        #expect(reading.line(targetElement: nil, keyboardElement: nil, name: appName)
            == "앞 앱 at.studio.AsideBrowser · 보내려던 앱 dev.herdr.app · 요소 읽기 실패")
    }

    @Test("시스템 조회가 실패하면 오류 번호와 대신 쓴 AXFocused를 적는다", arguments: [
        (true, true, "true"), (false, false, "false"), (nil, nil, "읽기 실패"),
    ] as [(Bool?, Bool?, String)])
    func systemQueryFailed(elementIsFocused: Bool?, state: Bool?, label: String) {
        let reading = FocusReading(
            target: .init(pid: 42, isPanel: false), frontmostPID: 42, keyboardApp: .failed(-25204), elementIsFocused: elementIsFocused
        )
        #expect(reading.state == state)
        #expect(reading.line(targetElement: "AXGroup", keyboardElement: nil, name: appName)
            == "앞 앱 dev.herdr.app · 키보드 앱 조회 실패(-25204) · AXFocused \(label) · 요소 AXGroup")
    }

    @Test("붙여넣을 때 눌려 있던 수식키와 보안 입력은 있을 때만 적는다")
    func unusualKeyboardState() {
        let reading = FocusReading(target: .init(pid: 42, isPanel: false), frontmostPID: 42, keyboardApp: .app(42), elementIsFocused: nil)
        #expect(reading.line(
            targetElement: "AXTextArea", keyboardElement: nil, heldModifiers: .shift, secureInput: true, name: appName
        ) == "앞 앱 dev.herdr.app · 키보드 같은 앱 · 요소 AXTextArea · 눌린 키 ⇧ · 보안 입력 켜짐")
    }

    @Test("패널로 보낼 때는 앞 앱이 달라도 그 패널이 키보드를 쥐고 있으면 통과한다")
    func panelKeepsTheKeyboard() {
        let reading = FocusReading(
            target: .init(pid: 43, isPanel: true), frontmostPID: 42, keyboardApp: .app(43), elementIsFocused: nil
        )
        #expect(reading.state == true)
        #expect(reading.line(targetElement: "AXTextArea", keyboardElement: nil, name: appName)
            == "앞 앱 dev.herdr.app · 키보드 at.studio.AsideBrowser(패널) · 요소 AXTextArea")
    }

    @Test("패널이 닫혀 키보드가 앞 앱으로 돌아가면 넣지 않는다")
    func panelClosed() {
        let reading = FocusReading(
            target: .init(pid: 43, isPanel: true), frontmostPID: 42, keyboardApp: .app(42), elementIsFocused: nil
        )
        #expect(reading.state == false)
        #expect(reading.line(targetElement: "AXTextArea", keyboardElement: nil, name: appName)
            == "앞 앱 dev.herdr.app · 보내려던 앱 at.studio.AsideBrowser · 키보드 같은 앱 · 요소 AXTextArea")
    }

    @Test("패널은 시스템 조회가 실패하면 AXFocused만으로 통과시키지 않는다")
    func panelNeedsSystemEvidence() {
        // 앱별 AXFocused는 그 앱 안의 포커스일 뿐, 앞 앱이 아닌 앱이 키보드를 쥐었다는 증거가 아니다.
        let reading = FocusReading(
            target: .init(pid: 43, isPanel: true), frontmostPID: 42, keyboardApp: .failed(-25204), elementIsFocused: true
        )
        #expect(reading.state == nil)
    }
}
