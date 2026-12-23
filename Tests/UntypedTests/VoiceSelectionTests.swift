import Foundation
import Testing
@testable import Untyped

struct VoiceSelectionTests {
    private func select(_ part: String, in text: String, reported: String? = nil) throws -> VoiceSelection {
        try VoiceSelection(text: text, range: (text as NSString).range(of: part, options: .backwards), reported: reported)
    }

    @Test func outerWhitespaceStaysOutOfTheRange() throws {
        let selection = try select("\n  내일 봐요 😀 \n", in: "공지\n  내일 봐요 😀 \n끝", reported: "\n  내일 봐요 😀 \n")
        #expect(selection.selected == "내일 봐요 😀")
        let plan = try VoiceEditPlan.replacing(selection, with: #"{"replacement":"\n내일 뵙겠습니다 😀\n\n"}"#)
        #expect(plan.result == "공지\n  내일 뵙겠습니다 😀 \n끝")
    }

    @Test func onlyTheSelectedOccurrenceChanges() throws {
        let selection = try select("확인했습니다.", in: "확인했습니다. 진행합니다. 확인했습니다.", reported: "확인했습니다.")
        let plan = try VoiceEditPlan.replacing(selection, with: #"{"replacement":"감사합니다."}"#)
        #expect(plan.result == "확인했습니다. 진행합니다. 감사합니다.")
        #expect(plan.patches == [.init(range: selection.range, replacement: "감사합니다.")])
    }

    @Test func emptyReplacementDeletes() throws {
        let plan = try VoiceEditPlan.replacing(select("나", in: "가 나 다"), with: #"{"replacement":""}"#)
        #expect(plan.result == "가  다")
    }

    @Test(arguments: [
        NSRange(location: -1, length: 1), NSRange(location: 2, length: 3),
        NSRange(location: 9, length: 1), NSRange(location: 1, length: .max),
    ])
    func rangeOutsideTheTextIsRejected(range: NSRange) {
        #expect(throws: VoiceEditPlan.Failure.unreadableSelection) {
            try VoiceSelection(text: "가나다라", range: range, reported: nil)
        }
    }

    @Test func splitCharactersBlankAndMismatchedSelectionsAreRejected() {
        #expect(throws: VoiceEditPlan.Failure.invalidBoundary) {
            try VoiceSelection(text: "가😀나", range: NSRange(location: 1, length: 1), reported: nil)
        }
        #expect(throws: VoiceEditPlan.Failure.blankSelection) { try select(" \n ", in: "가 \n 나") }
        #expect(throws: VoiceEditPlan.Failure.unreadableSelection) { try select("나", in: "가나다", reported: "다") }
    }

    @Test func sameTextIsReportedInsteadOfPasted() throws {
        let selection = try select("나", in: "가 나 다")
        #expect(throws: VoiceEditPlan.Failure.unchanged) {
            try VoiceEditPlan.replacing(selection, with: #"{"replacement":" 나 "}"#)
        }
    }

    @Test(arguments: ["나를 바꿨습니다", "{}", #"{"replacement":null}"#, #"{"edits":[]}"#])
    func answersWithoutAReplacementAreRejected(json: String) throws {
        let selection = try select("나", in: "가 나 다")
        #expect(throws: DecodingError.self) { try VoiceEditPlan.replacing(selection, with: json) }
    }

    /// 지우라는 지시는 빈 문자열로만 온다. 공백만 온 응답으로 글을 지우지 않는다.
    @Test(arguments: [#"{"replacement":" "}"#, #"{"replacement":"\n"}"#])
    func whitespaceOnlyReplacementDoesNotDelete(json: String) throws {
        let selection = try select("나", in: "가 나 다")
        #expect(throws: VoiceEditPlan.Failure.blankReplacement) { try VoiceEditPlan.replacing(selection, with: json) }
    }

    /// 글로 붙여넣으면 이미지와 첨부는 되살릴 수 없다.
    @Test func selectionWithAnAttachmentIsRejected() {
        #expect(throws: VoiceEditPlan.Failure.containsAttachment) { try select("그림 \u{FFFC} 참고", in: "앞 그림 \u{FFFC} 참고 뒤") }
        #expect(throws: Never.self) { try select("뒤", in: "앞 그림 \u{FFFC} 참고 뒤") }
    }
}
