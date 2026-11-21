import Foundation

extension LocalBookService {
    public static let lengthBasedTOC = "@local:character-sections"

    public func previewTextChapters(book: Book, mode: String) throws -> LocalBookImportReport {
        var book = book
        book.tocUrl = mode
        let chapters = try loadChapters(book: book).chapters
        book.totalChapterNum = chapters.count
        book.latestChapterTitle = chapters.last?.title
        return LocalBookImportReport(book: book, chapters: chapters)
    }

    public func chapterRuleCounts(book: Book, rules: [TxtTocRule]) throws -> [Int64: Int] {
        let input = try read(book)
        var counts: [Int64: Int] = [:]
        for rule in rules where rule.enable {
            guard !rule.rule.isEmpty, !headingMatches(data: input.data, encoding: input.encoding,
                bomLength: input.bomLength, pattern: rule.rule, usesFirstCapture: false).isEmpty else {
                counts[rule.id] = 0
                continue
            }
            counts[rule.id] = chapters(data: input.data, encoding: input.encoding, bomLength: input.bomLength,
                                       book: book, fallbackTitle: book.name, selectedRule: rule)
                .filter { !$0.isVolume }.count
        }
        return counts
    }

    func lengthBasedChapters(data: Data, encoding: String.Encoding, bomLength: Int, book: Book) throws -> [BookChapter] {
        guard let text = String(data: data.dropFirst(bomLength), encoding: encoding) else {
            throw LocalBookError.unreadableEncoding
        }
        var chapters: [BookChapter] = []
        var start = text.startIndex
        var cursor = start
        var startByte = bomLength
        var characters = 0
        var boundary: (index: String.Index, characters: Int)?
        func appendChapter(through end: String.Index) throws {
            guard let encoded = String(text[start..<end]).data(using: encoding) else {
                throw LocalBookError.unreadableEncoding
            }
            let endByte = end == text.endIndex ? data.count : min(startByte + encoded.count, data.count)
            var chapter = BookChapter(url: "", title: "第 \(chapters.count + 1) 节", bookUrl: book.bookUrl, index: chapters.count)
            chapter.start = Int64(startByte)
            chapter.end = Int64(endByte)
            chapter.baseUrl = book.bookUrl
            chapters.append(chapter)
            start = end
            startByte = endByte
        }
        while cursor < text.endIndex {
            let character = text[cursor]
            text.formIndex(after: &cursor)
            characters += 1
            if character.isNewline, characters >= 2_400 { boundary = (cursor, characters) }
            if characters >= 3_000, let cut = boundary {
                try appendChapter(through: cut.index)
                characters -= cut.characters
                boundary = nil
            } else if characters >= 3_600 {
                try appendChapter(through: cursor)
                characters = 0
            }
        }
        if cursor > start { try appendChapter(through: cursor) }
        return finalized(chapters, book: book)
    }

    public func remapTextProgress(from previous: Book, oldChapter: BookChapter?, to report: LocalBookImportReport) throws -> Book {
        var book = report.book
        guard let first = report.chapters.first(where: { !$0.isVolume }) else {
            book.durChapterIndex = 0
            book.durChapterTitle = nil
            book.durChapterPos = 0
            return book
        }
        let input = try read(previous)
        let oldStart = max(input.bomLength, Int(oldChapter?.start ?? Int64(input.bomLength)))
        let oldEnd = min(input.data.count, Int(oldChapter?.end ?? Int64(input.data.count)))
        let oldText = oldStart < oldEnd ? String(data: input.data[oldStart..<oldEnd], encoding: input.encoding) ?? "" : ""
        let leading = oldText.range(of: #"^[\n\s]+"#, options: .regularExpression)
            .map { oldText[$0].utf16.count } ?? 0
        let offset = min(oldText.utf16.count, max(0, previous.durChapterPos + (leading > 0 ? leading - 2 : 0)))
        let byte = min(Int64(input.data.count),
                       byteOffsetMap(oldText, encoding: input.encoding, initialOffset: min(oldStart, input.data.count))[offset])
        let chapter = report.chapters.last { !$0.isVolume && ($0.start ?? 0) <= byte } ?? first
        let start = min(Int(chapter.start ?? 0), Int(byte))
        let prefix = String(data: input.data[start..<Int(byte)], encoding: input.encoding) ?? ""
        let position = prefix.replacingOccurrences(of: #"^[\n\s]+"#, with: "　　", options: .regularExpression).utf16.count
        book.durChapterIndex = chapter.index
        book.durChapterTitle = chapter.title
        book.durChapterPos = offset == 0 && start == oldStart ? 0 : position
        return book
    }
    @discardableResult
    func applyWordCounts(
        _ chapters: inout [BookChapter],
        data: Data,
        encoding: String.Encoding
    ) -> Int {
        var total = 0
        for index in chapters.indices where !chapters[index].isVolume {
            let start = max(Int(chapters[index].start ?? 0), 0)
            let end = min(max(Int(chapters[index].end ?? Int64(start)), start), data.count)
            guard start < end else {
                chapters[index].wordCount = ""
                continue
            }
            let text = String(data: data.subdata(in: start..<end), encoding: encoding) ?? ""
            let count = text.utf16.count
            chapters[index].wordCount = wordCountFormat(count)
            total += count
        }
        return total
    }

    func wordCountFormat(_ words: Int) -> String {
        guard words > 0 else { return "" }
        guard words > 10_000 else { return "\(words)字" }
        let value = Double(words) / 10_000
        let rounded = (value * 10).rounded() / 10
        if rounded.rounded() == rounded { return "\(Int(rounded))万字" }
        return String(format: "%.1f万字", rounded)
    }

    func byteOffsetMap(_ content: String, encoding: String.Encoding, initialOffset: Int) -> [Int64] {
        var offsets = [Int64](repeating: Int64(initialOffset), count: content.utf16.count + 1)
        var utf16Index = 0
        var byteOffset = initialOffset
        for scalar in content.unicodeScalars {
            let scalarText = String(scalar)
            let unitCount = scalarText.utf16.count
            let byteCount = (encoding == .utf16LittleEndian || encoding == .utf16BigEndian || encoding == .utf16)
                ? unitCount * 2
                : (scalarText.data(using: encoding, allowLossyConversion: true)?.count ?? 0)
            if unitCount > 1 {
                for step in 1..<unitCount { offsets[utf16Index + step] = Int64(byteOffset) }
            }
            utf16Index += unitCount
            byteOffset += byteCount
            offsets[utf16Index] = Int64(byteOffset)
        }
        return offsets
    }

}
