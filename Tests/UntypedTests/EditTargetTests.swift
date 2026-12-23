import Foundation
import Testing
@testable import Untyped

/// 위치를 셀 때 줄바꿈을 빼먹는 편집기까지 흉내 낸다. counts는 n번째 줄바꿈을 세는지다.
private struct Editor {
    let value: String
    let counts: (Int) -> Bool
    private(set) var selection = NSRange(location: 0, length: 0)

    init(_ value: String, counts: @escaping (Int) -> Bool) {
        self.value = value
        self.counts = counts
    }

    /// 앱이 받은 위치를 실제 글의 범위로 바꿔 선택하고, 선택된 글을 돌려준다.
    mutating func select(_ range: NSRange) -> String {
        var offsets: [Int] = []
        var breaks = 0
        for (index, unit) in value.utf16.enumerated() {
            if unit == 10 {
                breaks += 1
                if !counts(breaks) { continue }
            }
            offsets.append(index)
        }
        guard NSMaxRange(range) <= offsets.count else { return "" }
        guard range.length > 0 else {
            selection = NSRange(location: range.location < offsets.count ? offsets[range.location] : value.utf16.count, length: 0)
            return ""
        }
        let start = offsets[range.location]
        selection = NSRange(location: start, length: offsets[NSMaxRange(range) - 1] + 1 - start)
        return (value as NSString).substring(with: selection)
    }

    func pasting(_ text: String) -> String { (value as NSString).replacingCharacters(in: selection, with: text) }
}

/// 수정 하나를 적용한 결과. 자리를 확정하지 못해 거부했으면 nil이다.
@MainActor
private func edit(_ text: String, _ old: String, _ new: String, counts: @escaping (Int) -> Bool) async throws -> (actual: String?, expected: String) {
    let plan = try VoiceEditPlan.decode(
        String(decoding: JSONEncoder().encode(["edits": [["old": old, "new": new]]]), as: UTF8.self), original: text
    )
    let patch = try #require(plan.patches.first)
    guard let target = EditTarget(range: patch.range, replacement: patch.replacement, in: text) else { return (nil, plan.result) }
    var editor = Editor(text, counts: counts)
    let chosen = await target.select(skippingBreaksFirst: false) { range, expected in
        EditTarget.isExpected(expected, selected: editor.select(range))
    }
    return (chosen == nil ? nil : editor.pasting(target.replacement), plan.result)
}

@MainActor
struct EditTargetTests {
    private static let everyBreak: @Sendable (Int) -> Bool = { _ in true }
    private static let noBreak: @Sendable (Int) -> Bool = { _ in false }

    @Test(arguments: [
        ("첫 줄 😀\n둘째 줄은 이것입니다.\n끝", "이것입니다", "저것입니다"),
        ("가\n나\n다\n내일 회의 합니다", "내일 회의", "내일 오전 회의"),
        ("금액\n10000원", "10000원", "11000원"),
        ("첫째\n둘째\n할 수 있다", "할 수", "할수"),
        ("가\n\n나다라", "가\n\n나", "가\n추가\n나"),
        ("가\n나 다", "가\n나", "가 라"),
        ("가\n나 다", "가\n나", "가나"),
        ("인사\n감사합니다", "감사합니다", "감사합니다.\n끝"),
        ("인사\n감사합니다", "인사", "인사말"),
        ("가족\n👨‍👩‍👧 사진", "👨‍👩‍👧 사진", "👨‍👩‍👧 새 사진"),
        ("네.\n네.\n아니요. 네네", "아니요. 네네", "아니요. 네"),
    ])
    func editsLandOnTheIntendedText(text: String, old: String, new: String) async throws {
        for counts in [Self.everyBreak, Self.noBreak] {
            let (actual, expected) = try await edit(text, old, new, counts: counts)
            #expect(actual == expected)
        }
    }

    /// 어떤 편집기에서도 다른 자리를 고치지 않는다. 일부 줄바꿈만 세는 편집기에서는 거부해도 된다.
    @Test func noEditorEverChangesTheWrongPlace() async throws {
        let text = """
            이번 분기 목표는 신규 사용자 확보입니다.
            광고 예산을 2000만 원 늘렸고 가입 전환율은 3.2%에서 4.1%로 올랐습니다.

            할 일
            - 온보딩 화면 고치기
            - 할 수 있는 일부터 하기
            - 하하하 하하 하
            다음 회의는 10월 10일 10시 10분입니다. 할 수 있으면 자료를 미리 봐 주세요.
            """
        let words = text.split(whereSeparator: \.isWhitespace)
        var refused = 0
        var total = 0
        for counts in [Self.everyBreak, Self.noBreak, { $0 % 2 == 0 }] {
            for word in words {
                // 메인 액터를 오래 붙잡으면 시간을 재는 다른 테스트가 실패한다.
                await Task.yield()
                let start = NSRange(word.startIndex..<word.endIndex, in: text)
                for (range, replacement) in [
                    (NSRange(location: start.location, length: 0), "새 "), (NSRange(location: NSMaxRange(start), length: 0), "만"),
                    (NSRange(location: start.location, length: 1), "가"), (start, "단어"), (start, ""),
                ] + (NSMaxRange(start) < text.utf16.count ? [(NSRange(location: NSMaxRange(start), length: 1), "")] : []) {
                    total += 1
                    var editor = Editor(text, counts: counts)
                    guard let target = EditTarget(range: range, replacement: replacement, in: text),
                          await target.select(skippingBreaksFirst: false, choose: { range, expected in
                              EditTarget.isExpected(expected, selected: editor.select(range))
                          }) != nil
                    else { refused += 1; continue }
                    #expect(editor.pasting(target.replacement) == (text as NSString).replacingCharacters(in: range, with: replacement))
                }
            }
        }
        // 두 방식 모두 다루는 편집기에서는 거부하지 않는다.
        #expect(refused < total / 3)
    }

    /// 이미지와 첨부는 글로 다시 붙이면 되살릴 수 없으므로 함께 바꾸지 않는다.
    @Test func attachmentsAreNeverPulledIntoTheEdit() throws {
        let text = "가\n\u{FFFC}나"
        let target = try #require(EditTarget(range: NSRange(location: 3, length: 0), replacement: "새", in: text))
        #expect(target.text == "나" && target.replacement == "새나")
        #expect(EditTarget(range: NSRange(location: 3, length: 0), replacement: "새", in: "가\n\u{FFFC}") == nil)
    }

    @Test func textThatNeverDiffersIsRefused() {
        #expect(EditTarget(range: NSRange(location: 3, length: 1), replacement: "호", in: "하하\n하하\n하하") != nil)
        #expect(EditTarget(range: NSRange(location: 3, length: 0), replacement: "호", in: "가\n\n") == nil)
    }

    /// 한 번 알아낸 방식을 다음 수정에서 먼저 쓴다.
    @Test func theFoundCountingIsReported() async throws {
        let text = "첫 줄\n둘째 줄"
        let target = try #require(EditTarget(range: NSRange(location: 4, length: 2), replacement: "세 번째", in: text))
        for (counts, skips) in [(Self.everyBreak, false), (Self.noBreak, true)] {
            var editor = Editor(text, counts: counts)
            let chosen = await target.select(skippingBreaksFirst: false) { EditTarget.isExpected($1, selected: editor.select($0)) }
            #expect(chosen?.skipsBreaks == skips)
        }
    }

    @Test func onlyTheIntendedTextCountsAsSelected() {
        #expect(EditTarget.isExpected("이것", selected: "이것"))
        #expect(!EditTarget.isExpected("이것", selected: "것입"))
        #expect(!EditTarget.isExpected(" ", selected: "줄"))
        #expect(!EditTarget.isExpected("이 것", selected: "이것"))
        #expect(EditTarget.isExpected("다.\n끝", selected: "다.\n\n끝"))
        #expect(!EditTarget.isExpected("다.\n끝", selected: "다.\n끝 "))
        #expect(!EditTarget.isExpected("다.\n끝", selected: "다.\n끝\n"))
    }
}
