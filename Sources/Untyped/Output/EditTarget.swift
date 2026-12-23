import Foundation

/// 웹 편집기에서 부분 수정할 자리.
///
/// Chromium 편집기는 선택 위치를 셀 때 줄바꿈을 빼먹는다. 그대로 선택하면 둘째 줄부터 뒤쪽의 다른 글자가 잡히고, 고칠
/// 글이 짧으면 우연히 같은 글자가 잡혀 구별할 수도 없다. 그래서 입력창에서 한 번만 나오는 앞뒤 글까지 먼저 선택해 보고,
/// 그 글이 잡힌 계산법으로만 고칠 자리를 고른다.
struct EditTarget: Equatable {
    /// 선택할 글. 양 끝이 줄바꿈이거나 글자를 넣기만 하는 수정은 자리를 정확히 가리킬 수 없어 옆 글자까지 넓힌 것이다.
    let text: String
    let replacement: String
    private let position: Position
    private let context: Context?

    private struct Position: Equatable {
        let countingBreaks: NSRange
        let skippingBreaks: NSRange

        init(_ range: NSRange, in source: NSString) {
            let before = EditTarget.breaks(in: NSRange(location: 0, length: range.location), of: source)
            countingBreaks = range
            skippingBreaks = NSRange(
                location: range.location - before, length: range.length - EditTarget.breaks(in: range, of: source)
            )
        }
    }

    private struct Context: Equatable {
        let text: String
        let position: Position
    }

    /// 자리를 확실히 고를 수 없으면 nil이다.
    init?(range: NSRange, replacement: String, in field: String) {
        let source = field as NSString
        func hasBreak(before end: Int) -> Bool { Self.breaks(in: NSRange(location: 0, length: end), of: source) > 0 }
        // 줄 끝에 넣을 때는 앞에 줄바꿈이 없어도 아랫줄 처음과 같은 위치가 된다.
        let isAtLineEnd = range.length == 0 && range.location < source.length
            && Self.breaks(in: source.rangeOfComposedCharacterSequence(at: range.location), of: source) > 0
        guard hasBreak(before: NSMaxRange(range)) || isAtLineEnd else {
            // 앞에 줄바꿈이 없으면 어느 계산법이든 위치가 같다.
            text = source.substring(with: range)
            self.replacement = replacement
            position = Position(range, in: source)
            context = nil
            return
        }
        guard let widened = Self.widened(range, in: source) else { return nil }
        let prefix = source.substring(with: NSRange(location: widened.location, length: range.location - widened.location))
        let suffix = source.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(widened) - NSMaxRange(range)))
        // 이미지와 첨부는 글로 다시 붙이면 되살릴 수 없다.
        guard !(prefix + suffix).contains("\u{FFFC}") else { return nil }
        text = source.substring(with: widened)
        self.replacement = prefix + replacement + suffix
        position = Position(widened, in: source)
        guard hasBreak(before: NSMaxRange(widened)) else { context = nil; return }
        guard let around = Self.uniqueText(around: widened, in: source) else { return nil }
        context = Context(text: source.substring(with: around), position: Position(around, in: source))
    }

    /// choose는 범위를 선택하고 기대한 글이 잡혔는지 돌려준다. 고를 수 없으면 nil이다.
    @MainActor
    func select(
        skippingBreaksFirst: Bool, choose: (NSRange, String) async -> Bool
    ) async -> (range: NSRange, skipsBreaks: Bool)? {
        guard let context else {
            return await choose(position.countingBreaks, text) ? (position.countingBreaks, skippingBreaksFirst) : nil
        }
        for skips in [skippingBreaksFirst, !skippingBreaksFirst] {
            let around = skips ? context.position.skippingBreaks : context.position.countingBreaks
            guard await choose(around, context.text) else { continue }
            let range = skips ? position.skippingBreaks : position.countingBreaks
            return await choose(range, text) ? (range, skips) : nil
        }
        return nil
    }

    /// 문단 사이의 줄바꿈 개수는 전체 값과 선택 문자열에서 다를 수 있다. 그 밖에는 정확히 같아야 한다. 공백까지 무시하면
    /// 한 칸 더 잡힌 선택을 받아들인다.
    static func isExpected(_ expected: String, selected: String) -> Bool {
        if TextInserter.exactlyMatches(selected, expected) { return true }
        guard selected.first?.isNewline == false, selected.last?.isNewline == false else { return false }
        return selected.split(whereSeparator: \.isNewline) == expected.split(whereSeparator: \.isNewline)
    }

    private static func breaks(in range: NSRange, of source: NSString) -> Int {
        source.substring(with: range).reduce(0) { $0 + ($1.isNewline ? $1.utf16.count : 0) }
    }

    /// 양 끝이 줄바꿈이 아닌 글자가 될 때까지 넓힌다. 줄바꿈을 빼고 세면 윗줄 끝과 아랫줄 처음이 같은 위치다.
    private static func widened(_ range: NSRange, in source: NSString) -> NSRange? {
        func previous(_ location: Int) -> NSRange? {
            location > 0 ? source.rangeOfComposedCharacterSequence(at: location - 1) : nil
        }
        func next(_ location: Int) -> NSRange? {
            location < source.length ? source.rangeOfComposedCharacterSequence(at: location) : nil
        }
        func isBreak(_ character: NSRange) -> Bool { breaks(in: character, of: source) > 0 }

        var result = range
        if range.length == 0 {
            let neighbours = [previous(range.location), next(range.location)].compactMap(\.self)
                .filter { source.substring(with: $0) != "\u{FFFC}" }
            guard let neighbour = neighbours.first(where: { !isBreak($0) }) ?? neighbours.first else { return nil }
            result = neighbour
        }
        while let first = next(result.location), isBreak(first) {
            guard let character = previous(result.location) else { return nil }
            result = NSUnionRange(character, result)
        }
        while let last = previous(NSMaxRange(result)), isBreak(last) {
            guard let character = next(NSMaxRange(result)) else { return nil }
            result = NSUnionRange(result, character)
        }
        return result
    }

    /// range 둘레에서, 공백을 빼고 보아도 입력창에 한 번만 나오는 글을 찾는다. 양 끝은 공백이 아니다.
    private static func uniqueText(around range: NSRange, in source: NSString) -> NSRange? {
        let field = (source as String).filter { !$0.isWhitespace } as NSString
        var margin = 0
        while true {
            let start = max(0, range.location - margin)
            let end = min(source.length, NSMaxRange(range) + margin)
            let rough = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
            let raw = source.substring(with: rough)
            let leading = raw.prefix(while: \.isWhitespace).utf16.count
            let trailing = raw.reversed().prefix(while: \.isWhitespace).reduce(0) { $0 + $1.utf16.count }
            if leading < rough.length {
                let trimmed = NSRange(location: rough.location + leading, length: rough.length - leading - trailing)
                let needle = source.substring(with: trimmed).filter { !$0.isWhitespace }
                let first = field.range(of: needle, options: .literal)
                let rest = NSRange(location: first.location + 1, length: field.length - first.location - 1)
                if breaks(in: NSRange(location: 0, length: NSMaxRange(trimmed)), of: source) > 0,
                   field.range(of: needle, options: .literal, range: rest).location == NSNotFound {
                    return trimmed
                }
            }
            guard rough.length < source.length else { return nil }
            margin = max(1, margin * 2)
        }
    }
}
