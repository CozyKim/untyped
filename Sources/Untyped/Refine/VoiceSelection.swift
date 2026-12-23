import Foundation

/// 입력창에서 선택한 글. 앞뒤 공백과 줄바꿈은 range에서 빼 두어 모델이 바꾸지 못한다.
struct VoiceSelection: Equatable, Sendable {
    /// 입력창 전체. 모델이 문맥으로 참고한다.
    let text: String
    /// 공백을 뺀 선택 범위(UTF-16).
    let range: NSRange
    let selected: String

    /// reported는 앱이 알려 준 선택 문자열이다. 웹 편집기처럼 선택 범위와 전체 값의 기준이 어긋난 곳에서
    /// 엉뚱한 글을 고치지 않도록 잘라 낸 글과 비교한다. nil이거나 비어 있으면 비교하지 않는다.
    init(text: String, range: NSRange, reported: String?) throws {
        let source = text as NSString
        // location + length는 넘칠 수 있어 빼서 비교한다.
        guard range.location >= 0, range.length >= 0, range.location <= source.length,
              range.length <= source.length - range.location
        else { throw VoiceEditPlan.Failure.unreadableSelection }
        let raw = source.substring(with: range)
        if let reported, !reported.isEmpty, !reported.utf16.elementsEqual(raw.utf16) {
            throw VoiceEditPlan.Failure.unreadableSelection
        }
        guard source.rangeOfComposedCharacterSequences(for: range) == range else {
            throw VoiceEditPlan.Failure.invalidBoundary
        }
        let leading = raw.prefix(while: \.isWhitespace)
        let inner = raw[leading.endIndex...]
        guard let last = inner.lastIndex(where: { !$0.isWhitespace }) else {
            throw VoiceEditPlan.Failure.blankSelection
        }
        // 접근성 값에서 이미지와 첨부는 U+FFFC 한 글자다. 글로 다시 붙여넣으면 되살릴 수 없다.
        guard !inner.contains("\u{FFFC}") else { throw VoiceEditPlan.Failure.containsAttachment }
        self.text = text
        selected = String(inner[...last])
        self.range = NSRange(location: range.location + leading.utf16.count, length: selected.utf16.count)
    }
}
