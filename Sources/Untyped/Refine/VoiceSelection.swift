import Foundation

/// 입력창에서 선택한 글. 앞뒤 공백과 줄바꿈은 떼어 두었다가 그대로 되돌려, 모델이 바꾸지 못한다.
struct VoiceSelection: Equatable, Sendable {
    /// 입력창 전체. 모델이 문맥으로 참고한다.
    let text: String
    /// 공백을 뺀 선택 범위(UTF-16). 바뀐 결과를 계산하고 확인하는 데만 쓴다. 붙여넣기는 화면의 선택에 한다.
    let range: NSRange
    let selected: String
    let leading: String
    let trailing: String

    /// reported는 앱이 알려 준 선택 문자열이다. 범위로 잘라 낸 글과 다르면 이쪽이 실제 선택이다 — Chromium은
    /// 편집기의 선택 위치를 셀 때 줄바꿈을 빼먹는다. nil이거나 비어 있으면 범위만 믿는다.
    init(text: String, range: NSRange, reported: String?) throws {
        let source = text as NSString
        // location + length는 넘칠 수 있어 빼서 비교한다.
        let isInside = range.location >= 0 && range.length >= 0 && range.location <= source.length
            && range.length <= source.length - range.location
        let slice = isInside ? source.substring(with: range) : nil
        let reported = reported.flatMap { $0.isEmpty ? nil : $0 }
        guard let raw = reported ?? slice else { throw VoiceEditPlan.Failure.unreadableSelection }
        let rangeIsReliable = slice.map { $0.utf16.elementsEqual(raw.utf16) } ?? false
        if rangeIsReliable, source.rangeOfComposedCharacterSequences(for: range) != range {
            throw VoiceEditPlan.Failure.invalidBoundary
        }

        let leading = raw.prefix(while: \.isWhitespace)
        let inner = raw[leading.endIndex...]
        guard let last = inner.lastIndex(where: { !$0.isWhitespace }) else {
            throw VoiceEditPlan.Failure.blankSelection
        }
        // 접근성 값에서 이미지와 첨부는 U+FFFC 한 글자다. 글로 다시 붙여넣으면 되살릴 수 없다.
        guard !inner.contains("\u{FFFC}") else { throw VoiceEditPlan.Failure.containsAttachment }
        let selected = String(inner[...last])
        // 위치를 읽지 못했으면 NSNotFound라 그대로 더하면 넘친다.
        let start = min(max(range.location, 0), source.length) + leading.utf16.count
        if rangeIsReliable {
            self.range = NSRange(location: start, length: selected.utf16.count)
        } else if let found = Self.locate(selected, in: text, near: start) {
            self.range = found
        } else {
            throw VoiceEditPlan.Failure.unreadableSelection
        }
        self.text = text
        self.selected = selected
        self.leading = String(leading)
        trailing = String(raw[raw.index(after: last)...])
    }

    /// 공백과 줄바꿈을 무시하고 찾는다. 문단 사이의 줄바꿈 개수가 전체 값과 선택 문자열에서 다를 수 있다. 같은 글이
    /// 여러 번 나오면 줄바꿈을 빼고 센 위치가 가장 가까운 것을 고른다.
    private static func locate(_ selected: String, in text: String, near location: Int) -> NSRange? {
        var marks: [(character: Character, range: NSRange, offsetWithoutBreaks: Int)] = []
        var offset = 0
        var breaks = 0
        for character in text {
            let length = character.utf16.count
            if character.isNewline { breaks += length }
            if !character.isWhitespace {
                marks.append((character, NSRange(location: offset, length: length), offset - breaks))
            }
            offset += length
        }
        let needle = selected.filter { !$0.isWhitespace }.map { $0 }
        guard needle.count <= marks.count else { return nil }
        let matches = (0...(marks.count - needle.count)).filter { start in
            needle.indices.allSatisfy { marks[start + $0].character == needle[$0] }
        }
        let nearest = matches.min {
            abs(marks[$0].offsetWithoutBreaks - location) < abs(marks[$1].offsetWithoutBreaks - location)
        }
        return nearest.map { NSUnionRange(marks[$0].range, marks[$0 + needle.count - 1].range) }
    }
}
