import Foundation

/// 명령 실패에는 받아쓰기 폴백이 없다. 지시문을 입력창에 붙여넣지 않는다.
@MainActor
enum VoiceCommandProcessor {
    enum Outcome: Equatable {
        case edited(String), submitted, failed(String)

        var notice: String {
            switch self {
            case .edited: "입력창 수정 완료"
            case .submitted: "Enter 전송됨"
            case .failed(let reason): reason
            }
        }
    }

    /// 대상 앱 활성화 전 원래 앱의 포커스를 확인한다. 조회 실패도 이동으로 취급한다.
    static func prepareTarget(
        originIsCurrent: (() -> Bool)?, activate: () async -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, originIsCurrent?() == true else { return false }
        return await activate()
    }

    static func run(
        _ command: VoiceCommand, input: VoiceCommandInput?,
        edit: (String, String) async -> LLMTextResult,
        rewrite: (VoiceSelection, String) async -> LLMTextResult
    ) async -> Outcome {
        guard let input else { return .failed(VoiceCommandInput.Result.unavailable.notice) }
        guard !Task.isCancelled else { return .failed(VoiceCommandInput.Result.cancelled.notice) }
        switch command {
        case .submit:
            let result = input.submit()
            return result == .completed ? .submitted : .failed(result.notice)
        case .edit(let instruction):
            return await change(input) {
                let text = try editableText(of: input, instruction: instruction)
                return try VoiceEditPlan.decode(answer(await edit(text, instruction)), original: text)
            }
        case .rewrite(let instruction):
            return await change(input) {
                let text = try editableText(of: input, instruction: instruction)
                guard let picked = input.selection else { throw VoiceEditPlan.Failure.unreadableSelection }
                let selection = try VoiceSelection(text: text, range: picked.range, reported: picked.text)
                return try VoiceEditPlan.replacing(selection, with: answer(await rewrite(selection, instruction)))
            }
        }
    }

    /// 사용자에게 그대로 보여줄 중단 이유.
    private struct Stop: Error { let notice: String }

    private static func editableText(of input: VoiceCommandInput, instruction: String) throws -> String {
        guard !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Stop(notice: "수정할 내용을 함께 말해주세요 — 예: 수정, 내일을 오늘로 바꿔")
        }
        guard input.isCurrent() else { throw Stop(notice: VoiceCommandInput.Result.changed.notice) }
        guard let text = input.text, !text.isEmpty else { throw Stop(notice: "수정할 입력창 내용을 읽을 수 없음") }
        guard TextInserter.exactlyMatches(input.read(), text) else {
            throw Stop(notice: VoiceCommandInput.Result.changed.notice)
        }
        return text
    }

    private static func answer(_ result: LLMTextResult) throws -> String {
        switch result {
        case .failed(let reason): throw Stop(notice: "\(reason.label) — 수정 안 함")
        case .text(let json): return json
        }
    }

    private static func change(_ input: VoiceCommandInput, _ makePlan: () async throws -> VoiceEditPlan) async -> Outcome {
        do {
            let plan = try await makePlan()
            guard !plan.patches.isEmpty else { return .failed("수정할 부분을 특정할 수 없음 — 원문 유지") }
            let result = await input.apply(plan)
            return result == .completed ? .edited(plan.result) : .failed(input.failureReason() ?? result.notice)
        } catch let stop as Stop {
            return .failed(stop.notice)
        } catch let failure as VoiceEditPlan.Failure {
            return .failed(failure.localizedDescription)
        } catch {
            return .failed("수정 응답을 해석할 수 없음 — 원문 유지")
        }
    }
}
