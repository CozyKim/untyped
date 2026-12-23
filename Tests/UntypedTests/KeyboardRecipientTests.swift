import Foundation
import Testing
@testable import Untyped

@Suite("키보드를 받는 앱")
struct KeyboardRecipientTests {
    @Test("키보드를 쥔 앱이 앞 앱과 다르면 그 앱의 패널로 본다")
    func resolvesThePanelHoldingTheKeyboard() {
        #expect(KeyboardRecipient.resolve(frontmostPID: 42, keyboardApp: .app(43)) == .init(pid: 43, isPanel: true))
        #expect(KeyboardRecipient.resolve(frontmostPID: 42, keyboardApp: .app(42)) == .init(pid: 42, isPanel: false))
    }

    @Test("키보드를 쥔 앱을 읽지 못하면 앞 앱으로 본다")
    func fallsBackToTheFrontmostApp() {
        #expect(KeyboardRecipient.resolve(frontmostPID: 42, keyboardApp: .failed(-25204)) == .init(pid: 42, isPanel: false))
        #expect(KeyboardRecipient.resolve(frontmostPID: nil, keyboardApp: .failed(-25204)) == nil)
    }

    @Test("패널에는 녹음을 시작할 때 키보드를 쥔 그 패널일 때만 넣는다", arguments: [
        (KeyboardRecipient(pid: 43, isPanel: true), true),
        // 다듬는 사이에 뜬 다른 앱의 패널에 말한 내용이 들어가면 안 된다.
        (KeyboardRecipient(pid: 44, isPanel: true), false),
        (KeyboardRecipient(pid: 42, isPanel: false), false),
        // 같은 앱이라도 일반 창에서 시작했으면 다른 입력창이다.
        (KeyboardRecipient(pid: 43, isPanel: false), false),
        (nil, false),
    ] as [(KeyboardRecipient?, Bool)])
    func panelMustMatchTheStartOfTheRecording(start: KeyboardRecipient?, allowed: Bool) {
        #expect(KeyboardRecipient(pid: 43, isPanel: true).isAllowed(startedWith: start) == allowed)
    }

    @Test("앞 앱에는 어디서 시작했든 지금까지처럼 넣는다", arguments: [
        nil, KeyboardRecipient(pid: 41, isPanel: false), KeyboardRecipient(pid: 43, isPanel: true),
    ] as [KeyboardRecipient?])
    func frontmostAppIsAlwaysAllowed(start: KeyboardRecipient?) {
        #expect(KeyboardRecipient(pid: 42, isPanel: false).isAllowed(startedWith: start) == true)
    }
}
