import Foundation
import Testing
@testable import Untyped

/// 선택한 글이 없는 명령. 다시 쓰기 요청이 나가면 안 된다.
@MainActor
private func run(
    _ command: VoiceCommand, input: VoiceCommandInput?, edit: (String, String) async -> LLMTextResult
) async -> VoiceCommandProcessor.Outcome {
    await VoiceCommandProcessor.run(command, input: input, edit: edit) { _, _ in
        Issue.record("다시 쓰기 요청 금지"); return .failed(.noRefiner)
    }
}

/// 선택한 글을 다시 쓰는 명령. 부분 수정 요청이 나가면 안 된다.
@MainActor
private func rewrite(
    _ instruction: String, in field: Field, request: (VoiceSelection, String) async -> LLMTextResult
) async -> VoiceCommandProcessor.Outcome {
    await VoiceCommandProcessor.run(.rewrite(instruction), input: field.input, edit: { _, _ in
        Issue.record("부분 수정 요청 금지"); return .failed(.noRefiner)
    }, rewrite: request)
}

/// 붙여넣은 내용이 실제로 반영되는 입력창.
@MainActor
private final class Field {
    var value: String
    var writes = 0
    private let selection: (range: NSRange, text: String?)
    private let actual: NSRange

    /// offset은 앱이 알려 준 위치. 주지 않으면 실제 위치다.
    init(_ text: String, selecting part: String, reported: String? = nil, offset: Int? = nil) {
        value = text
        actual = (text as NSString).range(of: part)
        selection = (NSRange(location: offset ?? actual.location, length: actual.length), reported)
    }

    var input: VoiceCommandInput {
        VoiceCommandInput(text: value, isCurrent: { true }, read: { self.value }, writeRange: { range, replacement, expected in
            self.writes += 1
            self.value = (expected as NSString).replacingCharacters(in: range, with: replacement)
            return .completed
        }, postReturn: { Issue.record("수정 중 Enter 금지"); return true }, selection: selection, writeSelection: { replacement, after in
            // 화면에서 선택된 자리에 붙는다. 앱이 알려 준 위치와는 상관없다.
            self.writes += 1
            self.value = (self.value as NSString).replacingCharacters(in: self.actual, with: replacement)
            #expect(self.value == after)
            return .completed
        })
    }
}

@MainActor
struct VoiceCommandProcessorTests {
    @Test func partialWriteFailureExplainsTheActualStoppedStage() async {
        let input = VoiceCommandInput(
            text: "내일 회의", isCurrent: { true }, read: { "내일 회의" },
            writeRange: { _, _, _ in .unavailable }, postReturn: { false },
            failureReason: { "부분 수정 · 선택 범위 재조회 실패" }
        )
        let result = await run(.edit("내일을 오늘로"), input: input) { _, _ in
            .text(#"{"edits":[{"old":"내일","new":"오늘"}]}"#)
        }
        #expect(result == .failed("부분 수정 · 선택 범위 재조회 실패"))
    }

    @Test func invalidPatchSetsNeverWriteEvenWhenTheFirstPatchIsValid() async {
        var writes = 0
        let input = VoiceCommandInput(text: "내일 회의. 내일 발표.", isCurrent: { true }, read: { "내일 회의. 내일 발표." }, writeRange: { _, _, _ in
            writes += 1; return .completed
        }, postReturn: { Issue.record("수정 중 전송 금지"); return false })
        for json in [
            #"{"text":"입력창 전체를 다시 쓴 결과"}"#,
            #"{"edits":[{"old":"내일 회의","new":"오늘 회의"},{"old":"없는 문구","new":"오류"}]}"#,
            #"{"edits":[{"old":"내일","new":"오늘"}]}"#,
            #"{"edits":[]}"#,
        ] {
            let outcome = await run(.edit("일부 수정"), input: input) { _, _ in .text(json) }
            if case .failed = outcome {} else { Issue.record("유효하지 않은 수정은 원문을 유지해야 한다") }
        }
        #expect(writes == 0)
    }

    @Test func targetActivationRequiresCapturedOriginFocus() async {
        var activations = 0
        for guardFocus: (() -> Bool)? in [nil, { false }] {
            let prepared = await VoiceCommandProcessor.prepareTarget(originIsCurrent: guardFocus) {
                activations += 1; return true
            }
            #expect(!prepared)
        }
        #expect(activations == 0)
        var focusedElement = "web page"
        let originalElement = focusedElement
        let originIsCurrent = { focusedElement == originalElement }
        focusedElement = "another input in the same app"
        #expect(!(await VoiceCommandProcessor.prepareTarget(originIsCurrent: originIsCurrent) {
            activations += 1; return true
        }))
        #expect(activations == 0)
        focusedElement = originalElement
        #expect(await VoiceCommandProcessor.prepareTarget(originIsCurrent: originIsCurrent) {
            activations += 1; return true
        })
        #expect(activations == 1)
    }

    @Test func explicitDeletionCanClearTheWholeField() async {
        var value: String? = "삭제할 문장"
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { range, replacement, expected in
            value = (expected as NSString).replacingCharacters(in: range, with: replacement); return .completed
        }, postReturn: { false })
        let result = await run(.edit("내용을 모두 지워"), input: input) { _, _ in .text(#"{"edits":[{"old":"삭제할 문장","new":""}]}"#) }
        #expect(result == .edited(""))
        #expect(value == "")
    }

    @Test func editingUsesFieldTextAndDoesNotSubmit() async {
        var value: String? = "내일 회의. 발표는 제가 합니다."
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { range, replacement, expected in
            value = (expected as NSString).replacingCharacters(in: range, with: replacement); return .completed
        }, postReturn: { Issue.record("수정 중 Enter 금지"); return true })
        let result = await run(.edit("내일을 오늘로 바꿔"), input: input) { text, instruction in
            #expect(text == "내일 회의. 발표는 제가 합니다.")
            #expect(instruction == "내일을 오늘로 바꿔")
            return .text(#"{"edits":[{"old":"내일 회의.","new":"오늘 회의."}]}"#)
        }
        #expect(result == .edited("오늘 회의. 발표는 제가 합니다."))
        #expect(value == "오늘 회의. 발표는 제가 합니다.")
    }

    @Test func inferenceFailureDoesNotWriteInstructionOrPressReturn() async {
        var events = 0
        let input = VoiceCommandInput(text: "원문", isCurrent: { true }, read: { "원문" }, writeRange: { _, _, _ in events += 1; return .completed
        }, postReturn: { events += 1; return true })
        let result = await run(.edit("수정 지시"), input: input) { _, _ in .failed(.timeout) }
        if case .failed = result {} else { Issue.record("실패가 사용자에게 전달되어야 한다") }
        #expect(events == 0)
    }

    @Test func missingInstructionOrInputSkipsInference() async {
        let input = VoiceCommandInput(text: "원문", isCurrent: { true }, read: { "원문" }, writeRange: { _, _, _ in Issue.record("쓰기 금지"); return .unavailable
        }, postReturn: { false })
        for (command, target) in [(VoiceCommand.edit(""), input), (.edit("바꿔"), nil)] {
            let result = await run(command, input: target) { _, _ in
                Issue.record("불가능한 수정에서 서버 요청 금지"); return .text("오류")
            }
            if case .failed = result {} else { Issue.record("실패여야 한다") }
        }
    }

    @Test func submitSkipsInferenceAndDoesNotWriteCommand() async {
        var returns = 0
        let input = VoiceCommandInput(text: "원문", isCurrent: { true }, read: { "원문" }, writeRange: { _, _, _ in Issue.record("보내를 삽입하면 안 된다"); return .unavailable
        }, postReturn: { returns += 1; return true })
        let result = await run(.submit, input: input) { _, _ in
            Issue.record("보내는 LLM 요청 없음"); return .text("오류")
        }
        #expect(result == .submitted)
        #expect(returns == 1)
    }

    @Test func editRacingWithManualChangeDoesNotOverwrite() async {
        var value: String? = "원문"
        let input = VoiceCommandInput(text: value, isCurrent: { true }, read: { value }, writeRange: { _, _, _ in Issue.record("직접 수정한 내용을 덮어쓰면 안 된다"); return .unavailable
        }, postReturn: { false })
        let result = await run(.edit("바꿔"), input: input) { _, _ in
            value = "직접 편집"
            return .text(#"{"edits":[{"old":"원문","new":"수정문"}]}"#)
        }
        #expect(result == .failed(VoiceCommandInput.Result.changed.notice))
        #expect(value == "직접 편집")
    }

    @Test func rewriteReplacesOnlyTheSelectionAndPassesTheContext() async {
        let field = Field("안녕하세요. 내일 봐요. 끝.", selecting: "내일 봐요.", reported: "내일 봐요.")
        let result = await rewrite("정중하게", in: field) { selection, instruction in
            #expect(selection.text == "안녕하세요. 내일 봐요. 끝.")
            #expect(selection.selected == "내일 봐요.")
            #expect(instruction == "정중하게")
            return .text(#"{"replacement":"내일 뵙겠습니다."}"#)
        }
        #expect(result == .edited("안녕하세요. 내일 뵙겠습니다. 끝."))
        #expect(field.value == "안녕하세요. 내일 뵙겠습니다. 끝.")
    }

    @Test(arguments: [
        (LLMTextResult.text(#"{"replacement":"내일 봐요."}"#), "바뀐 내용 없음 — 원문 유지"),
        (.text("내일 뵙겠습니다."), "수정 응답을 해석할 수 없음 — 원문 유지"),
        (.failed(.truncated), "최대 토큰 초과 — 수정 안 함"),
        (.failed(.timeout), "다듬기 시간 초과 — 수정 안 함"),
    ])
    func failedRewritesLeaveTheFieldAlone(answer: LLMTextResult, notice: String) async {
        let field = Field("내일 봐요. 끝.", selecting: "내일 봐요.")
        #expect(await rewrite("정중하게", in: field) { _, _ in answer } == .failed(notice))
        #expect(field.writes == 0)
    }

    @Test func unreadableSelectionNeverReachesTheServer() async {
        let field = Field("내일 봐요. 끝.", selecting: "내일 봐요.", reported: "다른 글")
        let result = await rewrite("정중하게", in: field) { _, _ in
            Issue.record("읽지 못한 선택으로 요청 금지"); return .failed(.noRefiner)
        }
        #expect(result == .failed("선택한 글을 정확히 읽을 수 없음 — 원문 유지"))
        #expect(field.writes == 0)
    }

    @Test func editCommandIgnoresTheSelection() async {
        let field = Field("내일 봐요. 끝.", selecting: "끝.")
        let result = await run(.edit("내일을 모레로"), input: field.input) { text, _ in
            #expect(text == "내일 봐요. 끝.")
            return .text(#"{"edits":[{"old":"내일","new":"모레"}]}"#)
        }
        #expect(result == .edited("모레 봐요. 끝."))
        #expect(field.value == "모레 봐요. 끝.")
    }

    @Test func rewriteCanDeleteTheSelection() async {
        let field = Field("내일 봐요. 끝.", selecting: "내일 봐요.")
        #expect(await rewrite("지워줘", in: field) { _, _ in .text(#"{"replacement":""}"#) } == .edited(" 끝."))
        #expect(field.value == " 끝.")
    }

    @Test func rewriteStopsBeforeTheRequestWhenTheFieldChanged() async {
        let field = Field("내일 봐요. 끝.", selecting: "내일 봐요.")
        let captured = field.input
        field.value = "직접 편집"
        var moved = field.input
        moved = VoiceCommandInput(
            text: moved.text, isCurrent: { false }, read: moved.read, writeRange: moved.writeRange,
            postReturn: moved.postReturn, selection: captured.selection, writeSelection: moved.writeSelection
        )
        for input in [captured, moved] {
            let result = await VoiceCommandProcessor.run(.rewrite("정중하게"), input: input, edit: { _, _ in .failed(.noRefiner) }) { _, _ in
                Issue.record("바뀐 입력창으로 요청 금지"); return .failed(.noRefiner)
            }
            #expect(result == .failed(VoiceCommandInput.Result.changed.notice))
        }
        #expect(field.writes == 0)
    }

    @Test func rewritePastesOverTheLiveSelectionWithItsOuterWhitespace() async {
        let field = Field("첫 줄\n둘째 줄 \n끝", selecting: "둘째 줄 ", reported: "둘째 줄 ", offset: 3)
        let result = await rewrite("바꿔", in: field) { selection, _ in
            #expect(selection.selected == "둘째 줄")
            return .text(#"{"replacement":"새 줄"}"#)
        }
        #expect(result == .edited("첫 줄\n새 줄 \n끝"))
        #expect(field.value == "첫 줄\n새 줄 \n끝")
        #expect(field.writes == 1)
    }
}
