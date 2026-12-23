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
        #expect(throws: VoiceEditPlan.Failure.unreadableSelection) { try select("나", in: "가나다", reported: "라") }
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

    /// Chromium은 편집기의 선택 위치를 셀 때 줄바꿈을 빼먹는다. 앱이 알려 준 글이 실제 선택이므로 그 글을 찾는다.
    @Test func reportedTextIsFoundWhenTheOffsetSkipsLineBreaks() throws {
        let text = "첫 줄 😀\n둘째 줄은 이것입니다.\n넷째 줄 끝"
        let selection = try VoiceSelection(text: text, range: NSRange(location: 6, length: 12), reported: "둘째 줄은 이것입니다.")
        #expect(selection.range == NSRange(location: 7, length: 12))
        #expect(selection.selected == "둘째 줄은 이것입니다.")
        #expect(try VoiceEditPlan.replacing(selection, with: #"{"replacement":"바뀜"}"#).result == "첫 줄 😀\n바뀜\n넷째 줄 끝")
    }

    @Test func repeatedTextIsMatchedByItsOffset() throws {
        for (offset, index) in [(0, 0), (2, 3), (4, 6)] {
            let selection = try VoiceSelection(text: "네.\n네.\n네.", range: NSRange(location: offset, length: 2), reported: "네.")
            #expect(selection.range == NSRange(location: index, length: 2))
        }
    }

    /// 문단 사이의 줄바꿈 개수는 전체 값과 선택 문자열이 다를 수 있다. 모델에는 선택한 그대로 보낸다.
    @Test func lineBreaksMayDifferBetweenTheFieldAndTheSelection() throws {
        let selection = try VoiceSelection(text: "가 나\n다 라", range: NSRange(location: 2, length: 3), reported: " 나\n\n다 ")
        #expect(selection.selected == "나\n\n다")
        #expect(selection.range == NSRange(location: 2, length: 3))
        #expect(selection.leading == " " && selection.trailing == " ")
    }

    /// 줄바꿈 개수만 달리 알려 준 선택에서는 결과가 지금 글과 같을 수 있다. 붙여넣으면 끝났는지 알 수 없다.
    @Test func resultEqualToTheFieldIsReportedAsUnchanged() throws {
        let selection = try VoiceSelection(text: "나\n다", range: NSRange(location: 0, length: 3), reported: "나\n\n다")
        #expect(throws: VoiceEditPlan.Failure.unchanged) {
            try VoiceEditPlan.replacing(selection, with: #"{"replacement":"나\n다"}"#)
        }
    }
}
