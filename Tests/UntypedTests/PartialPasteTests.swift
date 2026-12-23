import AppKit
import Testing
@testable import Untyped

@MainActor
struct PartialPasteTests {
    @Test func ordinaryDictationPreservesMainPostedWithoutReceiptBehavior() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        let result = await TextInserter.insert(
            "일반 받아쓰기", into: board, settleDelay: .zero,
            targetValue: { Issue.record("일반 삽입은 입력값을 확인하지 않는다"); return nil },
            paste: { true }
        )
        #expect(result == .posted)
        #expect(board.string(forType: .string) == "일반 받아쓰기")
    }

    @Test func partialEditWithoutReceiptNeverRetriesOrRestoresThePayload() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        var posts = 0
        let result = await TextInserter.insert(
            "오늘", into: board, timeout: .milliseconds(20),
            expectedReplacement: (before: "내일 회의", after: "오늘 회의"),
            targetValue: { "내일 회의" }, paste: { posts += 1; return true }
        )
        #expect(result == .unconfirmed)
        #expect(posts == 1)
        #expect(board.string(forType: .string) == "오늘")
    }

    @Test func exactResultConfirmsReplacementEvenWhenNewWordAlreadyExists() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        var value = "내일 회의. 오늘 발표."
        let result = await TextInserter.insert(
            "오늘", into: board, timeout: .milliseconds(100),
            expectedReplacement: (before: "내일 회의. 오늘 발표.", after: "오늘 회의. 오늘 발표."),
            targetValue: { value }, paste: { value = "오늘 회의. 오늘 발표."; return true }
        )
        #expect(result == .inserted)
        #expect(board.string(forType: .string) == "clipboard")
    }

    @Test func deletionCanConfirmAnEmptyFieldWithoutSubmitting() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        var value = "삭제할 문장"
        let result = await TextInserter.insert(
            "", into: board, timeout: .milliseconds(100),
            expectedReplacement: (before: "삭제할 문장", after: ""),
            targetValue: { value }, paste: { value = ""; return true }
        )
        #expect(result == .inserted)
        #expect(value == "")
        #expect(board.string(forType: .string) == "clipboard")
    }

    @Test func changedBaselineNeverPostsAReplacement() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        let result = await TextInserter.insert(
            "xy", into: board, timeout: .milliseconds(100),
            expectedReplacement: (before: "é ab", after: "é xy"),
            targetValue: { "e\u{301} ab" },
            paste: { Issue.record("변경된 UTF-16 오프셋에 붙여넣기 금지"); return true }
        )
        #expect(result == .notReady)
        #expect(board.string(forType: .string) == "clipboard")
    }

    /// 앱이 글자를 바꿔 넣으면 기대한 값과 다르지만 붙여넣기는 이미 끝났다. 클립보드를 더 읽지 않는다.
    @Test func clipboardComesBackWhenTheAppAltersThePastedText() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        var value = "준비물"
        let result = await TextInserter.insert(
            "- 가\n- 나", into: board, timeout: .milliseconds(20),
            expectedReplacement: (before: "준비물", after: "- 가\n- 나"),
            targetValue: { value }, paste: { value = "• 가\n• 나"; return true }
        )
        #expect(result == .unconfirmed)
        #expect(board.string(forType: .string) == "clipboard")
    }

    /// 삭제는 Backspace만 보내므로 결과를 확인하지 못해도 클립보드를 돌려놓는다.
    @Test func clipboardComesBackAfterAnUnconfirmedDeletion() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        let result = await TextInserter.insert(
            "", into: board, timeout: .milliseconds(20),
            expectedReplacement: (before: "가 나", after: "가 "),
            targetValue: { "가 나" }, paste: { true }
        )
        #expect(result == .unconfirmed)
        #expect(board.string(forType: .string) == "clipboard")
    }

    /// 문단 편집기는 줄바꿈을 두 줄로, 한 줄 입력창은 공백으로 바꾼다. 글은 제대로 들어갔다.
    @Test(arguments: ["앞\n\n- 가\n\n- 나 뒤", "앞 - 가 - 나 뒤"])
    func changedLineBreaksStillCountAsInserted(pasted: String) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        var value = "앞\n\n준비물 뒤"
        let result = await TextInserter.insert(
            "- 가\n- 나", into: board, timeout: .seconds(2),
            expectedReplacement: (before: value, after: "앞\n\n- 가\n- 나 뒤"),
            targetValue: { value }, paste: { value = pasted; return true }
        )
        #expect(result == .inserted)
        #expect(board.string(forType: .string) == "clipboard")
    }

    /// 띄어쓰기만 고치는 수정은 바꾸기 전과도 공백만 다르다. 붙여넣기 전에 성공으로 보면 이전 클립보드가 들어간다.
    @Test func spacingOnlyEditWaitsForThePaste() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        let result = await TextInserter.insert(
            "내일 봐요", into: board, timeout: .milliseconds(500),
            expectedReplacement: (before: "내일봐요", after: "내일 봐요"),
            targetValue: { "내일봐요" }, paste: { true }
        )
        #expect(result == .unconfirmed)
        #expect(board.string(forType: .string) == "내일 봐요")
    }

    /// 결과를 확인한 직후 조회가 한 번 실패해도 클립보드는 돌아온다.
    @Test func confirmedEditRestoresTheClipboardWithoutReadingAgain() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("clipboard", forType: .string)
        var values: [String?] = ["내일", "오늘"]
        let result = await TextInserter.insert(
            "오늘", into: board, timeout: .milliseconds(100),
            expectedReplacement: (before: "내일", after: "오늘"),
            targetValue: { values.isEmpty ? nil : values.removeFirst() }, paste: { true }
        )
        #expect(result == .inserted)
        #expect(board.string(forType: .string) == "clipboard")
    }
}
