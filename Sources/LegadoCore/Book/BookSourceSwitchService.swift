import Foundation

public protocol BookSourceSearching: Sendable {
    func search(keyword: String, page: Int, sources: [BookSource]) async -> BookSearchReport
    func searchStream(keyword: String, sources: [BookSource]) -> AsyncStream<SourceSearchOutcome>
}

extension BookSourceSearching {
    public func searchStream(keyword: String, sources: [BookSource]) -> AsyncStream<SourceSearchOutcome> {
        AsyncStream { continuation in
            let task = Task {
                let report = await search(keyword: keyword, page: 1, sources: sources)
                for outcome in report.outcomes {
                    guard !Task.isCancelled else { break }
                    continuation.yield(outcome)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension BookSearchService: BookSourceSearching {
    public func searchStream(keyword: String, sources: [BookSource]) -> AsyncStream<SourceSearchOutcome> {
        searchOutcomes(keyword: keyword, sources: sources)
    }
}

public protocol BookDetailLoading: Sendable {
    func loadDetail(searchBook: SearchBook, source: BookSource) async -> BookDetailReport
}

extension NetworkBookService: BookDetailLoading {}

public struct BookSourceCandidate: Identifiable, Sendable, Equatable {
    public var book: SearchBook
    public var score: Int
    public var id: String { book.origin + "|" + book.bookURL }

    public init(book: SearchBook, score: Int) {
        self.book = book
        self.score = score
    }
}

public struct BookSourceSwitchReport: Sendable {
    public var book: Book
    public var chapters: [BookChapter]
    public var diagnostics: [RuleDiagnostic]
    public var exactChapterMatch: Bool
    public var verifiedContent: ChapterContentReport?

    public init(book: Book, chapters: [BookChapter], diagnostics: [RuleDiagnostic] = [], exactChapterMatch: Bool, verifiedContent: ChapterContentReport? = nil) {
        self.book = book
        self.chapters = chapters
        self.diagnostics = diagnostics
        self.exactChapterMatch = exactChapterMatch
        self.verifiedContent = verifiedContent
    }
}

public struct AvailableBookSource: Sendable {
    public var report: BookSourceSwitchReport
    public var source: BookSource

    public init(report: BookSourceSwitchReport, source: BookSource) {
        self.report = report
        self.source = source
    }
}

public enum BookSourceCandidateValidation: Sendable {
    case checking(BookSourceCandidate)
    case checked(BookSourceCandidate, BookSourceSwitchReport?)
}

public struct BookSourceProgressMapper: Sendable {
    public init() {}

    public func migrate(current: Book, replacement: Book, chapters: [BookChapter], now: Int64, requiresMatchingChapter: Bool = false) -> BookSourceSwitchReport {
        var migrated = replacement
        migrated.customTag = current.customTag
        migrated.customCoverUrl = current.customCoverUrl
        migrated.customIntro = current.customIntro
        migrated.group = current.group
        migrated.isPrivate = current.isPrivate
        migrated.order = current.order
        migrated.canUpdate = current.canUpdate
        migrated.readConfig = current.readConfig
        migrated.syncTime = current.syncTime
        migrated.lastCheckCount = 0
        migrated.lastCheckTime = now
        migrated.latestChapterTime = current.latestChapterTime
        migrated.totalChapterNum = chapters.count
        migrated.latestChapterTitle = chapters.last(where: { !$0.isVolume })?.title ?? chapters.last?.title

        let oldTitle = current.durChapterTitle ?? ""
        let normalizedOldTitle = normalize(oldTitle)
        let matchingIndices = chapters.indices.filter { index in
            let chapter = chapters[index]
            return (!requiresMatchingChapter || !chapter.isVolume)
                && (chapter.title == oldTitle || (!normalizedOldTitle.isEmpty && normalize(chapter.title) == normalizedOldTitle))
        }
        let exactIndex = requiresMatchingChapter ? matchingIndices.min {
            abs($0 - current.durChapterIndex) < abs($1 - current.durChapterIndex)
        } : matchingIndices.first
        let resolvedIndex: Int
        if let exactIndex {
            resolvedIndex = exactIndex
            migrated.durChapterPos = current.durChapterPos
        } else if !chapters.isEmpty {
            let denominator = max(current.totalChapterNum - 1, 1)
            let progress = min(max(Double(current.durChapterIndex) / Double(denominator), 0), 1)
            resolvedIndex = min(Int((progress * Double(max(chapters.count - 1, 0))).rounded()), chapters.count - 1)
            migrated.durChapterPos = 0
        } else {
            resolvedIndex = 0
            migrated.durChapterPos = 0
        }
        migrated.durChapterIndex = resolvedIndex
        migrated.durChapterTitle = chapters.indices.contains(resolvedIndex) ? chapters[resolvedIndex].title : nil
        migrated.durChapterTime = current.durChapterTime
        return .init(book: migrated, chapters: chapters, exactChapterMatch: exactIndex != nil)
    }

    private func normalize(_ value: String) -> String {
        String(value.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
        }).lowercased().replacingOccurrences(of: #"^第0+(?=\d)"#, with: "第", options: .regularExpression)
    }
}

public actor BookSourceSwitchService {
    private let searcher: any BookSourceSearching
    private let detailLoader: any BookDetailLoading
    private let chapterLoader: any ChapterListLoading
    private let contentLoader: any ChapterContentLoading
    private let chapterRepository: any BookChapterRepository
    private let mapper: BookSourceProgressMapper

    public init(
        searcher: any BookSourceSearching = BookSearchService(),
        detailLoader: any BookDetailLoading = NetworkBookService(),
        chapterLoader: any ChapterListLoading = NetworkBookService(),
        contentLoader: any ChapterContentLoading = NetworkBookService(),
        chapterRepository: any BookChapterRepository = FileBookChapterRepository.live(),
        mapper: BookSourceProgressMapper = .init()
    ) {
        self.searcher = searcher
        self.detailLoader = detailLoader
        self.chapterLoader = chapterLoader
        self.contentLoader = contentLoader
        self.chapterRepository = chapterRepository
        self.mapper = mapper
    }

    public func candidates(for book: Book, sources: [BookSource]) async -> [BookSourceCandidate] {
        var result: [BookSourceCandidate] = []
        for await update in candidateUpdates(for: book, sources: sources) {
            guard !Task.isCancelled else { return result }
            result = update
        }
        return result
    }

    public func candidateUpdates(for book: Book, sources: [BookSource]) -> AsyncStream<[BookSourceCandidate]> {
        let eligible = sources.enumerated()
            .filter { $0.element.enabled && $0.element.bookSourceUrl != book.origin && $0.element.searchUrl?.isEmpty == false }
            .sorted {
                if $0.element.customOrder != $1.element.customOrder { return $0.element.customOrder < $1.element.customOrder }
                return $0.offset < $1.offset
            }
            .map(\.element)
        guard !eligible.isEmpty else { return AsyncStream { $0.finish() } }
        let eligibleIDs = Set(eligible.map(\.id))
        let searcher = self.searcher
        // Updates are cumulative; a slow validator only needs the latest search snapshot.
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                var found: [String: SearchBook] = [:]
                for await outcome in searcher.searchStream(keyword: book.name, sources: eligible) {
                    guard !Task.isCancelled else { break }
                    for candidate in outcome.books where eligibleIDs.contains(candidate.origin) {
                        found[BookSourceCandidate(book: candidate, score: 0).id] = candidate
                    }
                    continuation.yield(Self.ranked(Array(found.values), for: book))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private nonisolated static func ranked(_ books: [SearchBook], for book: Book) -> [BookSourceCandidate] {
        let normalizedName = normalize(book.name)
        let normalizedAuthor = normalizeAuthor(book.author)
        return books.compactMap { candidate in
            guard normalize(candidate.name) == normalizedName else { return nil }
            let author = normalizeAuthor(candidate.author)
            var score = 100
            if !normalizedAuthor.isEmpty && author == normalizedAuthor { score += 80 }
            if candidate.latestChapterTitle?.isEmpty == false { score += 10 }
            score -= max(candidate.originOrder, 0)
            return BookSourceCandidate(book: candidate, score: score)
        }
        .sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.book.originName.localizedStandardCompare($1.book.originName) == .orderedAscending
        }
    }

    public func validatedCandidateUpdates(for book: Book, sources: [BookSource]) -> AsyncStream<BookSourceCandidateValidation> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    var checked = Set<String>()
                    var running = 0
                    for await candidates in self.candidateUpdates(for: book, sources: sources) {
                        for candidate in candidates where checked.insert(candidate.id).inserted {
                            guard !Task.isCancelled else { group.cancelAll(); return }
                            continuation.yield(.checking(candidate))
                            if running == 3 { await group.next(); running -= 1 }
                            guard !Task.isCancelled else { group.cancelAll(); return }
                            group.addTask {
                                guard let source = sources.first(where: { $0.id == candidate.book.origin }) else { return }
                                let report = await self.prepareSwitch(current: book, candidate: candidate.book, source: source, persistsDirectory: false)
                                if !Task.isCancelled { continuation.yield(.checked(candidate, report)) }
                            }
                            running += 1
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func saveDirectory(for report: BookSourceSwitchReport) async throws {
        try Task.checkCancellation()
        try await chapterRepository.save(report.chapters, bookURL: report.book.bookUrl)
    }

    public func prepareSwitch(
        current: Book,
        candidate: SearchBook,
        source: BookSource,
        now: Int64? = nil,
        persistsDirectory: Bool = true,
        requiresMatchingChapter: Bool = false
    ) async -> BookSourceSwitchReport? {
        guard !Task.isCancelled else { return nil }
        let detail = await detailLoader.loadDetail(searchBook: candidate, source: source)
        guard !Task.isCancelled else { return nil }
        let toc = await chapterLoader.loadChapters(book: detail.book, source: source, maxPages: 20)
        guard !Task.isCancelled, toc.chapters.contains(where: { !$0.isVolume }),
              !toc.diagnostics.contains(where: { $0.severity == .error }) else { return nil }
        var result = mapper.migrate(
            current: current,
            replacement: detail.book,
            chapters: toc.chapters,
            now: now ?? Int64(Date().timeIntervalSince1970 * 1_000),
            requiresMatchingChapter: requiresMatchingChapter
        )
        guard !requiresMatchingChapter || result.exactChapterMatch else { return nil }
        result.diagnostics = detail.diagnostics + toc.diagnostics
        let readableIndex = result.chapters.indices.dropFirst(result.book.durChapterIndex)
            .first(where: { !result.chapters[$0].isVolume })
            ?? result.chapters.indices.last(where: { !result.chapters[$0].isVolume })
        guard let readableIndex else { return nil }
        if readableIndex != result.book.durChapterIndex {
            result.book.durChapterIndex = readableIndex
            result.book.durChapterTitle = result.chapters[readableIndex].title
            result.book.durChapterPos = 0
        }
        let chapter = result.chapters[readableIndex]
        let nextURL = result.chapters.dropFirst(readableIndex + 1).first(where: { !$0.isVolume })?.url
        let content = await contentLoader.loadContent(
            book: result.book, chapter: chapter, source: source,
            nextChapterURL: nextURL, maxPages: 20
        )
        guard !Task.isCancelled,
              !content.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !content.diagnostics.contains(where: { $0.severity == .error }),
              !requiresMatchingChapter || !Self.isUnusableChapter(content.content) else { return nil }
        result.verifiedContent = content
        result.diagnostics += content.diagnostics
        do {
            if persistsDirectory { try await saveDirectory(for: result) }
        } catch {
            result.diagnostics.append(.init(
                severity: .error,
                code: "source_switch.persistence",
                message: "换源目录保存失败：\(error.localizedDescription)",
                rule: result.book.bookUrl
            ))
        }
        return result
    }

    private static let antiTheftKeywords = [
        "防盗", "请到正版", "正版阅读", "内容更新中", "正在手打中", "请稍后再看", "章节内容加载失败"
    ]

    public nonisolated static func isUnusableChapter(_ content: String) -> Bool {
        content.lazy.filter { !$0.isWhitespace }.prefix(50).count < 50 || isPlaceholderChapter(content)
    }

    public nonisolated static func isPlaceholderChapter(_ content: String) -> Bool {
        content.lazy.filter { !$0.isWhitespace }.prefix(300).count < 300 && antiTheftKeywords.contains { content.contains($0) }
    }

    private nonisolated static func within<Value: Sendable>(
        _ seconds: Int, operation: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        let work = Task {
            if let value = await operation() { continuation.yield(value) }
            continuation.finish()
        }
        let timer = Task {
            try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            continuation.finish()
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        return await stream.first { _ in true }
    }

    public func firstAvailableSource(
        for book: Book,
        sources: [BookSource],
        now: Int64? = nil,
        requiresMatchingChapter: Bool = false,
        progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async -> AvailableBookSource? {
        let scores = await SourceQuality.live?.scores() ?? [:]
        let eligible = sources.filter {
            $0.enabled && $0.id != book.origin && $0.searchUrl?.isEmpty == false
        }.sorted {
            let left = SourceQuality.rank(scores[$0.id]), right = SourceQuality.rank(scores[$1.id])
            return left == right ? $0.customOrder < $1.customOrder : left > right
        }
        await progress(0, eligible.count)
        let result = await Self.within(30) {
            await withTaskGroup(of: AvailableBookSource?.self) { group in
                var next = 0
                var checked = 0
                while !Task.isCancelled {
                    while next < eligible.count, next - checked < 8,
                          next == checked || SourceQuality.rank(scores[eligible[next].id]) == SourceQuality.rank(scores[eligible[checked].id]) {
                        let source = eligible[next]
                        group.addTask {
                            await Self.within(15) {
                                var tried = Set<String>()
                                for await candidates in await self.candidateUpdates(for: book, sources: [source]) {
                                    for candidate in candidates where tried.insert(candidate.id).inserted {
                                        let author = Self.normalizeAuthor(candidate.book.author)
                                        if requiresMatchingChapter, !author.isEmpty, !book.author.isEmpty,
                                           author != Self.normalizeAuthor(book.author) { continue }
                                        if let report = await self.prepareSwitch(
                                            current: book, candidate: candidate.book, source: source, now: now,
                                            persistsDirectory: false, requiresMatchingChapter: requiresMatchingChapter
                                        ) {
                                            return AvailableBookSource(report: report, source: source)
                                        }
                                    }
                                }
                                return nil
                            }
                        }
                        next += 1
                    }
                    guard let completed = await group.next(), !Task.isCancelled else { break }
                    checked += 1
                    await progress(checked, eligible.count)
                    if let completed {
                        group.cancelAll()
                        return completed
                    }
                }
                group.cancelAll()
                return nil
            }
        }
        guard var result, !Task.isCancelled else { return nil }
        if !requiresMatchingChapter {
            do { try await saveDirectory(for: result.report) }
            catch {
                result.report.diagnostics.append(.init(
                    severity: .error, code: "source_switch.persistence",
                    message: "换源目录保存失败：\(error.localizedDescription)", rule: result.report.book.bookUrl
                ))
            }
        }
        return result
    }

    private nonisolated static func normalize(_ value: String) -> String {
        String(value.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
        }).lowercased()
    }

    private nonisolated static func normalizeAuthor(_ value: String) -> String {
        normalize(value).replacingOccurrences(of: "作者", with: "").replacingOccurrences(of: "著", with: "")
    }
}
