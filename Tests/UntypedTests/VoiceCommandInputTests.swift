import Foundation
import Testing
@testable import Untyped

@MainActor
struct VoiceCommandInputTests {
    @Test func waitsForDelayedAccessibilitySelectionConfirmation() async {
        var selected = false
        let update = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))
            selected = true
        }
        let confirmed = await VoiceCommandInput.waitForSelection(
            timeout: .milliseconds(200), isCurrent: { true }, hasExpectedText: { true },
            matchesSelection: { selected }
        )
        await update.value
        #expect(confirmed)
    }

    @Test func selectionWaitStopsIfContentOrFocusChanges() async {
        for focused in [true, false] {
            #expect(!(await VoiceCommandInput.waitForSelection(
                timeout: .milliseconds(200), isCurrent: { focused }, hasExpectedText: { false },
                matchesSelection: { Issue.record("바뀐 입력창에서 선택을 기다리면 안 된다"); return true }
            )))
        }
    }

    @Test func normalizationChangeCannotShiftTheReplacementRange() async throws {
        let original = "é ab"
        var value: String? = original
        var writes = 0
        let input = VoiceCommandInput(text: original, isCurrent: { true }, read: { value }, writeRange: { _, _, _ in
            writes += 1; return .completed
        }, postReturn: { false })
        value = "e\u{301} ab"
        #expect(await input.apply(try plan(original, old: "ab", new: "xy")) == .changed)
        #expect(writes == 0)
    }

    private func plan(_ original: String, old: String, new: String) throws -> VoiceEditPlan {
        let data = try JSONSerialization.data(withJSONObject: ["edits": [["old": old, "new": new]]])
        return try VoiceEditPlan.decode(String(decoding: data, as: UTF8.self), original: original)
    }

    @Test func editsOnlyTheRequestedRangeAndPreservesContext() async throws {
        let original = "내일 회의합니다. 발표는 제가 합니다."
        var value: String? = original
        var writes: [(NSRange, String)] = []
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { range, replacement, expected in
            #expect(value == expected)
            writes.append((range, replacement))
            value = (expected as NSString).replacingCharacters(in: range, with: replacement)
            return .completed
        }, postReturn: { Issue.record("수정은 전송하지 않는다"); return true })
        #expect(await input.apply(try plan(original, old: "내일 회의합니다.", new: "오늘 회의합니다.")) == .completed)
        #expect(value == "오늘 회의합니다. 발표는 제가 합니다.")
        #expect(writes.count == 1)
        #expect(writes[0].0 == NSRange(location: 0, length: 2))
        #expect(writes[0].1 == "오늘")
    }

    @Test func manualChangesDuringInferenceAreNeverOverwritten() async throws {
        var value: String? = "내일 회의"
        var writes = 0
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { _, _, _ in
            writes += 1; return .completed
        }, postReturn: { true })
        value = "내일 회의, 직접 수정"
        #expect(await input.apply(try plan("내일 회의", old: "내일", new: "오늘")) == .changed)
        #expect(writes == 0)
    }

    @Test func changedFocusPreventsBothCommands() async throws {
        var focused = true
        var events = 0
        let input = VoiceCommandInput(text: "원문", isCurrent: { focused }, read: { "원문" }, writeRange: { _, _, _ in
            events += 1; return .completed
        }, postReturn: { events += 1; return true })
        focused = false
        #expect(await input.apply(try plan("원문", old: "원문", new: "수정문")) == .changed)
        #expect(input.submit() == .changed)
        #expect(events == 0)
    }

    @Test func explicitSubmitNeedsNoReadableTextAndPostsOnce() async throws {
        var returns = 0
        let input = VoiceCommandInput(text: nil, isCurrent: { true }, read: { nil }, writeRange: { _, _, _ in
            Issue.record("전송은 텍스트를 쓰지 않는다"); return .unavailable
        }, postReturn: { returns += 1; return true })
        #expect(input.submit() == .completed)
        #expect(returns == 1)
        #expect(await input.apply(try plan("원문", old: "원문", new: "문장")) == .unavailable)
    }

    @Test func unsupportedOrUnconfirmedWritesReportFailure() async throws {
        let input = VoiceCommandInput(text: "원문", isCurrent: { true }, read: { "원문" }, writeRange: { _, _, _ in .unavailable }, postReturn: { false })
        let edit = try plan("원문", old: "원문", new: "수정문")
        #expect(await input.apply(edit) == .unavailable)
        #expect(input.submit() == .unavailable)
        let unconfirmed = VoiceCommandInput(text: "원문", isCurrent: { true }, read: { "원문" }, writeRange: { _, _, _ in .completed }, postReturn: { true })
        #expect(await unconfirmed.apply(edit) == .unconfirmed)
    }

    @Test func cancelledCommandsHaveNoSideEffects() async throws {
        var events = 0
        let input = VoiceCommandInput(text: "원문", isCurrent: { true }, read: { "원문" }, writeRange: { _, _, _ in
            events += 1; return .completed
        }, postReturn: { events += 1; return true })
        let edit = try plan("원문", old: "원문", new: "수정문")
        let task = Task { @MainActor in
            #expect(await input.apply(edit) == .cancelled)
            #expect(input.submit() == .cancelled)
        }
        task.cancel()
        await task.value
        #expect(events == 0)
    }

    @Test func multipleRangeWritesUseOriginalOffsetsFromTheEnd() async throws {
        let original = "내일 회의. 발표는 김 대리."
        var value: String? = original
        var locations: [Int] = []
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { range, replacement, expected in
            #expect(value == expected)
            locations.append(range.location)
            value = (expected as NSString).replacingCharacters(in: range, with: replacement)
            return .completed
        }, postReturn: { false })
        let edit = try VoiceEditPlan.decode(#"{"edits":[{"old":"내일","new":"오늘 저녁"},{"old":"김 대리","new":"이 과장"}]}"#, original: original)
        #expect(await input.apply(edit) == .completed)
        #expect(value == "오늘 저녁 회의. 발표는 이 과장.")
        #expect(locations == [11, 0])
    }

    @Test func interferenceBetweenPatchesStopsWithoutOverwritingUserEdits() async throws {
        let original = "내일 회의. 발표는 김 대리."
        var value: String? = original
        var writes = 0
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { range, replacement, expected in
            writes += 1
            value = (expected as NSString).replacingCharacters(in: range, with: replacement) + " 직접 편집"
            return .completed
        }, postReturn: { false })
        let edit = try VoiceEditPlan.decode(#"{"edits":[{"old":"내일","new":"오늘"},{"old":"김 대리","new":"이 과장"}]}"#, original: original)
        #expect(await input.apply(edit) == .unconfirmed)
        #expect(writes == 1)
        #expect(value == "내일 회의. 발표는 이 과장. 직접 편집")
    }

    @Test func selectionIsAbsentOnlyWhenTheAppSaysSo() {
        let range = NSRange(location: 2, length: 3)
        let selected = VoiceCommandInput.selection(range: .value(range), text: .value("가나다"))
        #expect(selected?.range == range && selected?.text == "가나다")
        #expect(VoiceCommandInput.selection(range: .value(range), text: .failed)?.range == range)
        #expect(VoiceCommandInput.selection(range: .value(NSRange(location: 2, length: 0)), text: .value("")) == nil)
        #expect(VoiceCommandInput.selection(range: .absent, text: .absent) == nil)
        #expect(VoiceCommandInput.selection(range: .failed, text: .value("")) == nil)
    }

    /// 읽지 못한 선택을 없는 것으로 보면 지시가 입력창 전체에 적용된다. 위치만 읽지 못했으면 글로 찾는다.
    @Test func selectionThatCannotBeReadIsRejectedLater() throws {
        let known = try #require(VoiceCommandInput.selection(range: .failed, text: .value(" 나")))
        #expect(try VoiceSelection(text: "가 나", range: known.range, reported: known.text).range == NSRange(location: 2, length: 1))
        for (range, text) in [
            (VoiceCommandInput.Read<NSRange>.failed, VoiceCommandInput.Read<String>.value("없는 글")),
            (.failed, .failed), (.failed, .absent), (.absent, .value("없는 글")),
        ] {
            let selection = try #require(VoiceCommandInput.selection(range: range, text: text))
            #expect(throws: VoiceEditPlan.Failure.unreadableSelection) {
                try VoiceSelection(text: "가나다", range: selection.range, reported: selection.text)
            }
        }
    }

    /// 마지막 수정 뒤에는 줄바꿈이 달라져도 된다. 뒤에 수정이 더 있으면 위치가 밀리므로 멈춘다.
    @Test func changedLineBreaksAreAcceptedOnlyAfterTheLastPatch() async throws {
        for (edits, expected) in [
            (#"{"edits":[{"old":"나","new":"라\n마"}]}"#, VoiceCommandInput.Result.completed),
            (#"{"edits":[{"old":"가","new":"바"},{"old":"나","new":"라\n마"}]}"#, .unconfirmed),
        ] {
            var value: String? = "가. 나. 다."
            var writes = 0
            let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { range, replacement, before in
                writes += 1
                value = (before as NSString).replacingCharacters(in: range, with: replacement).replacingOccurrences(of: "\n", with: "\n\n")
                return .completed
            }, postReturn: { false })
            #expect(await input.apply(try VoiceEditPlan.decode(edits, original: "가. 나. 다.")) == expected)
            #expect(writes == 1)
        }
    }

    /// Chromium 편집기는 위치를 셀 때 줄바꿈을 빼먹는다. 선택된 글을 보고 어느 쪽 위치인지 가린다.
    @Test func positionsAfterALineBreakAreTriedBothWays() {
        let text = "첫 줄 😀\n둘째 줄은 이것입니다.\n끝"
        let range = (text as NSString).range(of: "이것")
        let target = VoiceCommandInput.target(range, replacement: "저것", in: text)
        #expect(target.text == "이것" && target.replacement == "저것")
        #expect(target.candidates == [range, NSRange(location: range.location - 1, length: 2)])
        let across = VoiceCommandInput.target((text as NSString).range(of: "다.\n끝"), replacement: "다. 끝", in: text)
        #expect(across.candidates.last == NSRange(location: 16, length: 3))
        // 줄바꿈만 지우는 수정에서 길이가 0인 후보를 쓰면 Backspace가 앞 글자를 지운다.
        let newline = NSRange(location: 1, length: 1)
        #expect(VoiceCommandInput.target(newline, replacement: "", in: "가\n나").candidates == [newline])
    }

    @Test func positionsBeforeAnyLineBreakAreUsedAsTheyAre() {
        let target = VoiceCommandInput.target(NSRange(location: 2, length: 0), replacement: "실", in: "회의 시작\n끝")
        #expect(target.candidates == [NSRange(location: 2, length: 0)])
        #expect(target.replacement == "실")
    }

    /// 글자를 넣기만 하면 선택된 글이 없어 위치를 확인할 수 없다. 옆 글자를 함께 바꿔 확인한다.
    @Test(arguments: [("가\n회의 시작", 4, "의", "의실"), ("가\n회의", 2, "회", "실회"), ("가\n👨‍👩‍👧", 10, "👨‍👩‍👧", "👨‍👩‍👧실")])
    func insertionsAfterALineBreakIncludeANeighbour(text: String, location: Int, neighbour: String, replacement: String) {
        let target = VoiceCommandInput.target(NSRange(location: location, length: 0), replacement: "실", in: text)
        #expect(target.text == neighbour)
        #expect(target.replacement == replacement)
        #expect((text as NSString).substring(with: target.candidates[0]) == neighbour)
        #expect((text as NSString).replacingCharacters(in: target.candidates[0], with: target.replacement)
            == (text as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "실"))
    }

    @Test func onlyTheIntendedTextCountsAsSelected() {
        #expect(VoiceCommandInput.isExpected("이것", selected: "이것"))
        #expect(!VoiceCommandInput.isExpected("이것", selected: "것입"))
        #expect(!VoiceCommandInput.isExpected(" ", selected: "줄"))
        #expect(!VoiceCommandInput.isExpected("이 것", selected: "이것"))
        #expect(VoiceCommandInput.isExpected("다.\n끝", selected: "다.\n\n끝"))
    }
}
