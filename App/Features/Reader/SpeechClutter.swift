import Foundation

/// All ranges refer to the displayed chapter, in UTF-16 units.
struct SpeechClutter {
    struct Match {
        let range: NSRange
        let rule: String
    }
    let matches: [Match]
    let retained: [NSRange]
    private static let domain = try! NSRegularExpression(pattern:
        #"(?i)(?:(?:https?://|www\.)[a-z0-9-]+(?:\.[a-z0-9-]+)*|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:com|net|org|cn|cc|la|info)(?![a-z0-9-]))(?::[0-9]+)?(?:[/\?#][a-z0-9_~%/:?&=+#.@-]*)?"#)
    private static let note = try! NSRegularExpression(pattern: #"(?i)^(?:p\.?s[:.\s]|作者有话说|题外话|作者的话)"#)
    private static let terms = ["月票", "推荐票", "订阅", "打赏", "求收藏", "投票", "加更", "书友群", "QQ群", "公众号", "催更"]
    private static let punctuation = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
    private static func normalized(_ text: String) -> String {
        text.folding(options: .widthInsensitive, locale: nil).components(separatedBy: punctuation).joined()
    }

    init(_ text: String, title: String, enabled: Bool) {
        let source = text as NSString
        var hits: [Match] = []
        var first = true, afterword = false, offset = 0
        let titleKey = Self.normalized(title)
        while enabled && offset < source.length {
            var end = 0, contentEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let range = NSRange(location: offset, length: contentEnd - offset)
            let line = source.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let folded = line.folding(options: .widthInsensitive, locale: nil)
            let key = Self.normalized(line)
            let rule: String?
            if afterword || Self.note.firstMatch(in: folded, range: NSRange(location: 0, length: folded.utf16.count)) != nil {
                afterword = true
                rule = "c"
            } else if !line.isEmpty && first && !titleKey.isEmpty && key == titleKey { rule = "f" }
            else if line.rangeOfCharacter(from: Self.punctuation.union(.symbols).inverted) == nil { rule = "a" }
            else if ["本章完", "未完待续", "本章未完请点击下一页继续阅读"].contains(key) { rule = "e" }
            else if Self.terms.lazy.filter({ line.contains($0) }).prefix(2).count == 2 { rule = "d" }
            else { rule = nil }
            if let rule { hits.append(.init(range: NSRange(location: offset, length: end-offset), rule: rule)) }
            else {
                hits += Self.domain.matches(in: text, range: range).map { Match(range: $0.range, rule: "b") }
            }
            if !line.isEmpty { first = false }
            offset = end
        }
        matches = hits
        var spans: [NSRange] = []
        var cursor = 0
        for hit in hits {
            if cursor < hit.range.location { spans.append(NSRange(location: cursor, length: hit.range.location - cursor)) }
            cursor = NSMaxRange(hit.range)
        }
        if cursor < source.length { spans.append(NSRange(location: cursor, length: source.length - cursor)) }
        retained = spans
    }

    static var enabled: Bool { UserDefaults.standard.object(forKey: "speechSkipsClutter") as? Bool ?? true }
}

#if os(iOS) && !SWIFT_PACKAGE
extension ReaderSpeechProgress {
    func segments(_ text: String, offset: Int, online: Bool, byParagraph: Bool = true) -> [ReaderSpeechSegment] {
        let split = { (part: String) in online ? ReaderSpeechSegment.online(part) : ReaderSpeechSegment.split(part, byParagraph: byParagraph) }
        guard !chapter.isEmpty, !clutter.matches.isEmpty else { return split(text) }
        let slice = NSRange(location: offset, length: text.utf16.count)
        return clutter.retained.flatMap { span -> [ReaderSpeechSegment] in
            let intersection = NSIntersectionRange(span, slice)
            guard intersection.length > 0 else { return [] }
            let local = NSRange(location: intersection.location - offset, length: intersection.length)
            return split((text as NSString).substring(with: local)).map {
                .init(text: $0.text, range: NSRange(location: local.location + $0.range.location, length: $0.range.length))
            }
        }
    }

    func hasSpeech(from start: Int, to end: Int) -> Bool {
        guard !clutter.matches.isEmpty else { return true }
        let slice = NSRange(location: start, length: end-start)
        return clutter.retained.contains {
            let intersection = NSIntersectionRange(slice, $0)
            return intersection.length > 0 && !(chapter as NSString).substring(with: intersection).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func highlight(paragraph: NSRange, position: Int) -> NSRange? {
        guard !clutter.matches.isEmpty else { return paragraph }
        return clutter.retained.first(where: { NSLocationInRange(position, $0) }).map { NSIntersectionRange(paragraph, $0) }
    }
}
#endif
