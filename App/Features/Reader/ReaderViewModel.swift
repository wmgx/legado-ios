import SwiftUI
#if SWIFT_PACKAGE
import LegadoCore
#endif

struct ReaderParagraph: Identifiable, Equatable {
    let id: Int
    let text: String
}

struct ReaderScrollChapter: Identifiable, Equatable {
    let id: Int
    let title: String
    let content: String
    var error: String? = nil
}

enum ReaderPositionResolver {
    static func chapterPosition(fraction: Double, text: String, pageRanges: [NSRange]) -> Int {
        let source = text as NSString
        guard source.length > 0 else { return 0 }
        let fraction = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        let proposed: Int
        if pageRanges.isEmpty { proposed = Int((fraction * Double(source.length - 1)).rounded()) }
        else { proposed = pageRanges[Int((fraction * Double(pageRanges.count - 1)).rounded())].location }
        return source.rangeOfComposedCharacterSequence(at: min(max(proposed, 0), source.length - 1)).location
    }

    static func renderedLocation(position: Int, prefixLength: Int, renderedLength: Int) -> Int {
        let lastLocation = max(renderedLength, 1) - 1
        let prefix = min(max(prefixLength, 0), lastLocation)
        return prefix + min(max(position, 0), lastLocation - prefix)
    }
}

@MainActor
final class ReaderViewModel: ObservableObject {
    let presentation = ReaderChapterPresentation()
    @Published var conversion = UserDefaults.standard.integer(forKey: "chineseConversion")
    @Published private(set) var isLoading = false
    @Published private(set) var rawTitle: String
    @Published private(set) var rawContent = ""
    @Published private(set) var diagnostics: [RuleDiagnostic] = []
    @Published private(set) var currentIndex: Int
    @Published private(set) var chapterLoadGeneration = 0
    @Published private(set) var paragraphs: [ReaderParagraph] = []
    @Published private(set) var requestedPosition: Int
    @Published private(set) var loadedFromCache = false
    @Published private(set) var hasLoadedCurrentChapter = false
    @Published private(set) var rawPreviousTitle = ""
    @Published private(set) var rawPreviousContent = ""
    @Published private(set) var rawContinuationTitle = ""
    @Published private(set) var rawContinuationContent = ""
    @Published private(set) var isPreviousWindowReady = false
    @Published private(set) var isContinuationWindowReady = false
    @Published private(set) var rawScrollChapters: [ReaderScrollChapter] = []
    @Published private(set) var scrollRevision = 0
    @Published private(set) var isLoadingScrollAhead = false
    @Published private(set) var isLoadingScrollBehind = false

    @Published private(set) var book: Book
    private(set) var chapters: [BookChapter] {
        didSet { chapterNumbers = nil }
    }
    var progressSaveTask: Task<Void, Never>?
    var progressSaveGeneration = 0
    private var chapterNumbers: [Int]?
    var readableChapterCounts: (current: Int, total: Int) {
        if chapterNumbers == nil {
            var number = 0
            chapterNumbers = chapters.map { chapter in
                if !chapter.isVolume { number += 1 }
                return number
            }
        }
        let numbers = chapterNumbers ?? []
        return (numbers.indices.contains(currentIndex) ? numbers[currentIndex] : 0, max(numbers.last ?? 0, 1))
    }
    private(set) var source: BookSource?
    private let localService: LocalBookService
    private let sanitizer = ContentSanitizer()
    private let contentCoordinator: ChapterContentCoordinator
    private let settingsStore: ApplicationSettingsStore
    private(set) var preloadTask: Task<Void, Never>?
    private var preloadKey: String?
    private var isPreloadingEnabled = true
    private var demoChapterContent: String?
    private(set) var previousLoadedIndex: Int?
    private(set) var continuationLoadedIndex: Int?
    private var previousChapterError: String?
    private(set) var continuationChapterError: String?
    @Published private(set) var scrollRetries: Set<Int> = []
    private var sourceCacheNeedsInvalidation = false
    private var restoredChapterFailure = false
    private var pendingSourceContent: ChapterContentReport?

    func bookmarks(at position: Int, in bookmarks: [Bookmark], pageRange: NSRange? = nil) -> [Bookmark] {
        bookmarks.filter { bookmark in
            guard bookmark.bookName == book.name, bookmark.bookAuthor == book.author,
                  bookmark.resolvedChapterIndex(in: chapters) == currentIndex else { return false }
            if bookmark.chapterPosition == max(position, 0) { return true }
            if let pageRange, pageRange.length > 0 {
                return NSLocationInRange(bookmark.chapterPosition, pageRange)
            }
            return false
        }
    }

    func seedContinuousReading() {
        if hasLoadedCurrentChapter, rawScrollChapters.isEmpty {
            rawScrollChapters = [scrollChapterForCurrentContent()]
        }
    }

    func prepareContinuousReading(rules: [ReplaceRule]) async {
        guard hasLoadedCurrentChapter else { return }
        resumePreloading()
        seedContinuousReading()
        async let ahead: Void = extendContinuousReading(direction: 1, rules: rules)
        async let behind: Void = extendContinuousReading(direction: -1, rules: rules)
        _ = await (ahead, behind)
    }

    func extendContinuousReading(direction: Int, rules: [ReplaceRule]) async {
        let initialEdge = direction > 0 ? rawScrollChapters.last?.id : rawScrollChapters.first?.id
        guard let initialEdge, readableIndex(from: initialEdge, direction: direction) != nil else { return }
        if direction > 0 {
            guard !isLoadingScrollAhead else { return }
            isLoadingScrollAhead = true
        } else {
            guard !isLoadingScrollBehind else { return }
            isLoadingScrollBehind = true
        }
        let revision = scrollRevision
        defer {
            if revision == scrollRevision {
                if direction > 0 { isLoadingScrollAhead = false }
                else { isLoadingScrollBehind = false }
            }
        }
        for _ in 0..<2 {
            let edge = direction > 0 ? rawScrollChapters.last?.id : rawScrollChapters.first?.id
            guard let edge, let index = readableIndex(from: edge, direction: direction) else { return }
            let value = await loadAdjacentChapter(chapters[index], rules: rules)
            guard revision == scrollRevision, !Task.isCancelled else { return }
            // The viewport may have recycled this edge while the request was
            // in flight. Installing its result now would create a chapter gap.
            guard rawScrollChapters.contains(where: { $0.id == edge }) else { return }
            let chapter = ReaderScrollChapter(
                id: index, title: value.title, content: value.content, error: value.error
            )
            if !rawScrollChapters.contains(where: { $0.id == index }) {
                rawScrollChapters.append(chapter)
                rawScrollChapters.sort { $0.id < $1.id }
            }
        }
    }

    func retryContinuousChapter(index: Int, rules: [ReplaceRule]) async {
        guard chapters.indices.contains(index), !scrollRetries.contains(index) else { return }
        let revision = scrollRevision
        scrollRetries.insert(index)
        defer { if revision == scrollRevision { scrollRetries.remove(index) } }
        let value = await loadAdjacentChapter(chapters[index], rules: rules, forceRefresh: true)
        guard revision == scrollRevision, !Task.isCancelled,
              let slot = rawScrollChapters.firstIndex(where: { $0.id == index }) else { return }
        rawScrollChapters[slot] = .init(id: index, title: value.title, content: value.content, error: value.error)
        if currentIndex == index { setContinuousChapter(rawScrollChapters[slot]) }
    }

    @discardableResult
    func updateContinuousPosition(chapter index: Int) -> Bool {
        guard index != currentIndex,
              let chapter = rawScrollChapters.first(where: { $0.id == index }) else { return false }
        setContinuousChapter(chapter)
        return true
    }

    func retainContinuousChapters(_ indices: Set<Int>) {
        guard indices.contains(currentIndex) else { return }
        rawScrollChapters.removeAll { !indices.contains($0.id) }
    }

    private func setContinuousChapter(_ chapter: ReaderScrollChapter) {
        currentIndex = chapter.id
        restoredChapterFailure = false
        rawTitle = chapter.title
        rawContent = chapter.content
        paragraphs = Self.makeParagraphs(chapter.content)
        diagnostics = []
        hasLoadedCurrentChapter = true
        resumePreloading()
    }

    private func scrollChapterForCurrentContent() -> ReaderScrollChapter {
        .init(id: currentIndex, title: rawTitle, content: rawContent,
              error: currentChapterError)
    }

    private func clearContinuousReading() {
        scrollRevision &+= 1
        rawScrollChapters = []
        isLoadingScrollAhead = false
        isLoadingScrollBehind = false
        scrollRetries = []
    }

    init(
        book: Book,
        chapters: [BookChapter],
        initialIndex: Int,
        source: BookSource,
        service: any ChapterContentLoading = NetworkBookService(),
        cache: ChapterContentCache = .live(),
        coordinator: ChapterContentCoordinator? = nil,
        settingsStore: ApplicationSettingsStore = .shared
    ) {
        self.settingsStore = settingsStore
        let resolvedIndex = Self.validIndex(initialIndex, chapters: chapters)
        self.book = book
        self.chapters = chapters
        currentIndex = resolvedIndex
        self.source = source
        localService = .init()
        contentCoordinator = coordinator ?? .init(loader: service, cache: cache)
        requestedPosition = resolvedIndex == book.durChapterIndex ? max(book.durChapterPos, 0) : 0
        rawTitle = chapters.indices.contains(resolvedIndex) ? chapters[resolvedIndex].title : book.name
    }

    convenience init(demoBook book: Book, chapters: [BookChapter], initialIndex: Int, content: String) {
        self.init(book: book, chapters: chapters, initialIndex: initialIndex)
        self.rawContent = content
        demoChapterContent = content
        paragraphs = Self.makeParagraphs(content)
        hasLoadedCurrentChapter = true
    }

    init(
        book: Book,
        chapters: [BookChapter],
        initialIndex: Int,
        localService: LocalBookService = .init(),
        cache: ChapterContentCache = .live()
    ) {
        settingsStore = .shared
        let resolvedIndex = Self.validIndex(initialIndex, chapters: chapters)
        self.book = book
        self.chapters = chapters
        currentIndex = resolvedIndex
        source = nil
        self.localService = localService
        contentCoordinator = .init(cache: cache)
        requestedPosition = resolvedIndex == book.durChapterIndex ? max(book.durChapterPos, 0) : 0
        rawTitle = chapters.indices.contains(resolvedIndex) ? chapters[resolvedIndex].title : book.name
    }

    var currentChapter: BookChapter? { chapters.indices.contains(currentIndex) ? chapters[currentIndex] : nil }
    var nextChapter: BookChapter? { nextReadableChapter(after: currentIndex) }
    var canGoPrevious: Bool { navigationIndex(direction: -1) != nil }
    var canGoNext: Bool { navigationIndex(direction: 1) != nil }
    var hasChapterAfterContinuation: Bool {
        guard let index = navigationIndex(direction: 1) else { return false }
        return readableIndex(from: index, direction: 1) != nil
    }
    var hasPreviousWindow: Bool { previousLoadedIndex != nil }
    var hasContinuationWindow: Bool { continuationLoadedIndex != nil }
    var canEditContent: Bool { source != nil }
    private var isLocalEPUB: Bool {
        book.origin == "local" && URL(string: book.bookUrl)?.pathExtension.lowercased() == "epub"
    }

    var usesReplaceRules: Bool { book.readConfig?.useReplaceRule ?? true }
    var currentChapterError: String? {
        guard hasLoadedCurrentChapter, !isLoading,
              currentChapter?.isVolume != true else { return nil }
        return rawScrollChapters.first(where: { $0.id == currentIndex })?.error
            ?? diagnostics.first(where: { $0.severity == .error })?.message
            ?? (source != nil && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "当前书源没有返回正文。" : nil)
    }

    func bookForSourceSwitch(position: Int) -> Book {
        var current = book
        current.durChapterIndex = currentIndex
        current.durChapterTitle = currentChapter?.title
        current.durChapterPos = max(position, 0)
        current.totalChapterNum = chapters.count
        return current
    }

    func applyVerifiedSourceSwitch(_ report: BookSourceSwitchReport, source: BookSource, rules: [ReplaceRule]) async {
        guard let verified = report.verifiedContent,
              report.chapters.indices.contains(report.book.durChapterIndex) else {
            applySourceSwitch(report, source: source)
            return
        }

        let chapter = report.chapters[report.book.durChapterIndex]
        await contentCoordinator.invalidate(bookURL: report.book.bookUrl)
        await contentCoordinator.saveContent(verified, book: report.book, chapter: chapter, source: source)
        applySourceSwitch(report, source: source)
        sourceCacheNeedsInvalidation = false
        pendingSourceContent = nil
        installChapterContent(verified, chapter: chapter, rules: rules, fromCache: false)
        rawScrollChapters = [scrollChapterForCurrentContent()]
    }

    func applySourceSwitch(_ report: BookSourceSwitchReport, source: BookSource) {
        book = report.book
        chapters = report.chapters
        self.source = source
        demoChapterContent = nil
        sourceCacheNeedsInvalidation = true
        select(index: Self.validIndex(report.book.durChapterIndex, chapters: chapters), position: report.book.durChapterPos)
        pendingSourceContent = report.verifiedContent
    }

    func restoreChapterFailure(_ error: String) {
        restoredChapterFailure = true
        rawTitle = currentChapter?.title ?? ""
        hasLoadedCurrentChapter = true
        diagnostics = [.init(severity: .error, code: "content.sourceSwitchUndo", message: error, rule: currentChapter?.url ?? "")]
    }

    func applyLocalDirectory(book: Book, chapters: [BookChapter]) {
        self.book = book
        self.chapters = chapters
        select(index: Self.validIndex(book.durChapterIndex, chapters: chapters), position: book.durChapterPos)
    }

    func load(rules: [ReplaceRule], forceRefresh: Bool = false, prefetchNextChapter: Bool = true) async {
        isPreloadingEnabled = prefetchNextChapter
        if !prefetchNextChapter || forceRefresh { cancelPreloading() }
        guard (forceRefresh || (content.isEmpty && !restoredChapterFailure)), !isLoading else {
            if prefetchNextChapter { resumePreloading() }
            return
        }
        guard let chapter = currentChapter else { return }
        let requestedIndex = currentIndex
        let requestedGeneration = chapterLoadGeneration
        if forceRefresh {
            restoredChapterFailure = false
            pendingSourceContent = nil
            clearContinuousReading()
            rawContent = ""
            paragraphs = []
            diagnostics = []
            hasLoadedCurrentChapter = false
        }
        isLoading = true
        defer {
            if requestedGeneration == chapterLoadGeneration { isLoading = false }
        }
        let report: ChapterContentReport
        let fromCache: Bool
        if sourceCacheNeedsInvalidation {
            await contentCoordinator.invalidate(bookURL: book.bookUrl)
            guard requestedGeneration == chapterLoadGeneration, !Task.isCancelled else { return }
            sourceCacheNeedsInvalidation = false
        }
        if let demoChapterContent {
            fromCache = true
            report = .init(title: chapter.title, content: demoChapterContent)
        } else if let verified = pendingSourceContent, let source, !forceRefresh {
            pendingSourceContent = nil
            fromCache = false
            report = verified
            await contentCoordinator.saveContent(verified, book: book, chapter: chapter, source: source)
        } else if let source {
            let nextURL = nextReadableChapter(after: requestedIndex)?.url
            let result = await contentCoordinator.load(
                book: book,
                chapter: chapter,
                source: source,
                nextChapterURL: nextURL,
                forceRefresh: forceRefresh
            )
            fromCache = result.loadedFromCache
            report = result.report
        } else {
            fromCache = false
            do {
                report = try await Task.detached { [localService, book, chapter] in
                    try localService.loadContent(book: book, chapter: chapter)
                }.value
            } catch {
                report = .init(diagnostics: [
                    .init(severity: .error, code: "local.read", message: error.localizedDescription, rule: book.bookUrl)
                ])
            }
        }
        guard requestedGeneration == chapterLoadGeneration, !Task.isCancelled else { return }
        installChapterContent(report, chapter: chapter, rules: rules, fromCache: fromCache)
        if prefetchNextChapter { resumePreloading() }
    }

    private func installChapterContent(
        _ report: ChapterContentReport, chapter: BookChapter, rules: [ReplaceRule], fromCache: Bool
    ) {
        loadedFromCache = fromCache
        var effectiveChapter = chapter
        if let resolvedTitle = report.title { effectiveChapter.title = resolvedTitle }
        let processed = sanitizer.process(
            book: book,
            chapter: effectiveChapter,
            content: report.content,
            rules: usesReplaceRules && !isLocalEPUB ? rules : [],
            removeDuplicateTitle: isLocalEPUB
        )
        rawTitle = processed.title
        rawContent = processed.content
        paragraphs = Self.makeParagraphs(processed.content)
        diagnostics = report.diagnostics + processed.diagnostics
        hasLoadedCurrentChapter = true
    }

    func prepareAdjacentWindows() {
        let previousIndex = navigationIndex(direction: -1)
        if previousLoadedIndex != previousIndex {
            previousLoadedIndex = previousIndex
            rawPreviousTitle = previousIndex.map { chapters[$0].title } ?? ""
            rawPreviousContent = ""
            previousChapterError = nil
            isPreviousWindowReady = false
        }
        let nextIndex = navigationIndex(direction: 1)
        if continuationLoadedIndex != nextIndex {
            continuationLoadedIndex = nextIndex
            rawContinuationTitle = nextIndex.map { chapters[$0].title } ?? ""
            rawContinuationContent = ""
            continuationChapterError = nil
            isContinuationWindowReady = false
        }
    }

    func loadAdjacentChapters(rules: [ReplaceRule]) async {
        prepareAdjacentWindows()
        let requestedIndex = currentIndex
        let requestedGeneration = chapterLoadGeneration
        let previousIndex = previousLoadedIndex
        let nextIndex = continuationLoadedIndex
        let needsPrevious = previousIndex != nil && !isPreviousWindowReady
        let needsNext = nextIndex != nil && !isContinuationWindowReady

        async let previousValue: (title: String, content: String, error: String?)? = needsPrevious
            ? loadAdjacentChapter(chapters[previousIndex!], rules: rules)
            : nil
        async let nextValue: (title: String, content: String, error: String?)? = needsNext
            ? loadAdjacentChapter(chapters[nextIndex!], rules: rules)
            : nil
        let resolvedNext = await nextValue
        guard requestedGeneration == chapterLoadGeneration, requestedIndex == currentIndex, !Task.isCancelled else { return }
        if continuationLoadedIndex == nextIndex, needsNext {
            rawContinuationTitle = resolvedNext?.title ?? nextIndex.map { chapters[$0].title } ?? ""
            rawContinuationContent = resolvedNext?.content ?? ""
            continuationChapterError = resolvedNext?.error
            isContinuationWindowReady = true
        }
        let resolvedPrevious = await previousValue
        guard requestedGeneration == chapterLoadGeneration, requestedIndex == currentIndex, !Task.isCancelled else { return }
        if previousLoadedIndex == previousIndex, needsPrevious {
            rawPreviousTitle = resolvedPrevious?.title ?? previousIndex.map { chapters[$0].title } ?? ""
            rawPreviousContent = resolvedPrevious?.content ?? ""
            previousChapterError = resolvedPrevious?.error
            isPreviousWindowReady = true
        }
    }

    private func loadAdjacentChapter(
        _ chapter: BookChapter,
        rules: [ReplaceRule],
        forceRefresh: Bool = false
    ) async -> (title: String, content: String, error: String?) {
        let report: ChapterContentReport
        if let demoChapterContent {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-uiScrollRegression") {
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            #endif
            report = .init(title: chapter.title, content: demoChapterContent)
        } else if let source {
            report = await contentCoordinator.load(
                book: book,
                chapter: chapter,
                source: source,
                nextChapterURL: nextReadableChapter(after: chapter.index)?.url,
                forceRefresh: forceRefresh
            ).report
        } else {
            do {
                report = try await Task.detached { [localService, book, chapter] in
                    try localService.loadContent(book: book, chapter: chapter)
                }.value
            } catch {
                return (chapter.title, "", error.localizedDescription)
            }
        }
        var effectiveChapter = chapter
        if let resolvedTitle = report.title { effectiveChapter.title = resolvedTitle }
        let processed = sanitizer.process(
            book: book,
            chapter: effectiveChapter,
            content: report.content,
            rules: usesReplaceRules && !isLocalEPUB ? rules : [],
            removeDuplicateTitle: isLocalEPUB
        )
        let error = (report.diagnostics + processed.diagnostics).first(where: { $0.severity == .error })?.message
            ?? (processed.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && source != nil && !chapter.isVolume
                ? "当前书源没有返回正文。" : nil)
        return (processed.title, processed.content, error)
    }

    func saveEditedContent(_ value: String) async throws {
        guard let chapter = currentChapter, source != nil else { return }
        try await contentCoordinator.saveEditedContent(book: book, chapter: chapter, title: rawTitle, content: value)
        rawContent = value
        paragraphs = Self.makeParagraphs(value)
        loadedFromCache = true
        if let slot = rawScrollChapters.firstIndex(where: { $0.id == currentIndex }) {
            rawScrollChapters[slot] = scrollChapterForCurrentContent()
        }
    }

    func nextReadableIndex(after index: Int) -> Int? {
        readableIndex(from: index, direction: 1)
    }

    func nextSpeechContent(after index: Int? = nil, rules: [ReplaceRule]) async -> String? {
        guard let chapter = nextReadableChapter(after: index ?? currentIndex) else { return nil }
        let report: ChapterContentReport
        if let source {
            report = await contentCoordinator.load(
                book: book,
                chapter: chapter,
                source: source,
                nextChapterURL: nextReadableChapter(after: chapter.index)?.url
            ).report
        } else {
            do {
                report = try await Task.detached { [localService, book, chapter] in
                    try localService.loadContent(book: book, chapter: chapter)
                }.value
            } catch {
                return nil
            }
        }
        var effectiveChapter = chapter
        if let resolvedTitle = report.title { effectiveChapter.title = resolvedTitle }
        let value = sanitizer.process(
            book: book,
            chapter: effectiveChapter,
            content: report.content,
            rules: usesReplaceRules && !isLocalEPUB ? rules : [],
            removeDuplicateTitle: isLocalEPUB
        ).content
        guard !report.diagnostics.contains(where: { $0.severity == .error }),
              source == nil || !BookSourceSwitchService.isUnusableChapter(value) else { return nil }
        return value.isEmpty ? nil : displayed(value, index: chapter.index)
    }

    @discardableResult
    func toggleReplaceRules(position: Int? = nil) -> Book {
        var config = book.readConfig ?? BookReadConfig()
        config.useReplaceRule = !usesReplaceRules
        book.readConfig = config
        rawContent = ""
        pendingSourceContent = nil
        paragraphs = []
        diagnostics = []
        loadedFromCache = false
        hasLoadedCurrentChapter = false
        clearAdjacentChapters()
        if let position { requestedPosition = max(position, 0) }
        isLoading = false
        chapterLoadGeneration &+= 1
        return book
    }

    @discardableResult
    func useGlobalPageAnimation() -> Book {
        var config = book.readConfig ?? BookReadConfig()
        config.pageAnim = -1
        book.readConfig = config
        return book
    }

    @discardableResult
    func setTTSVoice(engine: String?, voice: String?) -> Book {
        var config = book.readConfig ?? BookReadConfig()
        config.ttsEngine = engine
        config.ttsVoice = voice
        book.readConfig = config
        return book
    }

    func goPrevious(position: Int = 0) {
        guard let value = navigationIndex(direction: -1) else { return }
        if isPreviousWindowReady, previousLoadedIndex == value {
            clearContinuousReading()
            promotePrevious(position: position)
        } else { select(index: value, position: position) }
    }

    func goNext(position: Int = 0) {
        guard let value = navigationIndex(direction: 1) else { return }
        if isContinuationWindowReady, continuationLoadedIndex == value {
            clearContinuousReading()
            promoteContinuation(position: position)
        } else { select(index: value, position: position) }
    }

    func promoteContinuation(position: Int) {
        guard let value = navigationIndex(direction: 1), hasContinuationWindow else {
            return
        }
        let oldIndex = currentIndex
        let oldTitle = rawTitle
        let oldContent = rawContent
        let oldError = currentChapterError
        let promotedError = continuationChapterError
        let promotedContentResolved = isContinuationWindowReady
        currentIndex = value
        restoredChapterFailure = false
        rawTitle = rawContinuationTitle.isEmpty ? chapters[value].title : rawContinuationTitle
        rawContent = rawContinuationContent
        paragraphs = Self.makeParagraphs(rawContinuationContent)
        diagnostics = promotedError.map { [RuleDiagnostic(severity: .error, code: "content.request", message: $0, rule: chapters[value].url)] } ?? []
        requestedPosition = max(position, 0)
        loadedFromCache = promotedContentResolved
        hasLoadedCurrentChapter = promotedContentResolved
        previousLoadedIndex = oldIndex
        rawPreviousTitle = oldTitle
        rawPreviousContent = oldContent
        previousChapterError = oldError
        isPreviousWindowReady = true
        continuationLoadedIndex = nil
        rawContinuationTitle = ""
        rawContinuationContent = ""
        continuationChapterError = nil
        isContinuationWindowReady = false
        isLoading = false
        chapterLoadGeneration &+= 1
        resumePreloading()
    }

    func promotePrevious(position: Int) {
        guard let value = navigationIndex(direction: -1), hasPreviousWindow else { return }
        let oldIndex = currentIndex
        let oldTitle = rawTitle
        let oldContent = rawContent
        let oldError = currentChapterError
        let promotedError = previousChapterError
        let promotedContentResolved = isPreviousWindowReady
        currentIndex = value
        restoredChapterFailure = false
        rawTitle = rawPreviousTitle.isEmpty ? chapters[value].title : rawPreviousTitle
        rawContent = rawPreviousContent
        paragraphs = Self.makeParagraphs(rawPreviousContent)
        diagnostics = promotedError.map { [RuleDiagnostic(severity: .error, code: "content.request", message: $0, rule: chapters[value].url)] } ?? []
        requestedPosition = max(position, 0)
        loadedFromCache = promotedContentResolved
        hasLoadedCurrentChapter = promotedContentResolved
        continuationLoadedIndex = oldIndex
        rawContinuationTitle = oldTitle
        rawContinuationContent = oldContent
        continuationChapterError = oldError
        isContinuationWindowReady = true
        previousLoadedIndex = nil
        rawPreviousTitle = ""
        rawPreviousContent = ""
        previousChapterError = nil
        isPreviousWindowReady = false
        isLoading = false
        chapterLoadGeneration &+= 1
        resumePreloading()
    }

    func select(index: Int, position: Int = 0) {
        guard chapters.indices.contains(index), !chapters[index].isVolume else { return }
        cancelPreloading()
        currentIndex = index
        restoredChapterFailure = false
        pendingSourceContent = nil
        rawTitle = chapters[index].title
        rawContent = ""
        paragraphs = []
        diagnostics = []
        requestedPosition = max(position, 0)
        loadedFromCache = false
        hasLoadedCurrentChapter = false
        clearAdjacentChapters()
        isLoading = false
        chapterLoadGeneration &+= 1
    }

    private func clearAdjacentChapters() {
        clearContinuousReading()
        previousChapterError = nil
        continuationChapterError = nil
        previousLoadedIndex = nil
        rawPreviousTitle = ""
        rawPreviousContent = ""
        isPreviousWindowReady = false
        continuationLoadedIndex = nil
        rawContinuationTitle = ""
        rawContinuationContent = ""
        isContinuationWindowReady = false
    }

    func paragraphID(at position: Int) -> Int? {
        paragraphs.last(where: { $0.id <= position })?.id ?? paragraphs.first?.id
    }

    var previousReadableIndex: Int? { navigationIndex(direction: -1) }
    var nextReadableIndex: Int? { navigationIndex(direction: 1) }

    private func navigationIndex(direction: Int) -> Int? {
        readableIndex(from: currentIndex, direction: direction)
    }

    private func readableIndex(from index: Int, direction: Int) -> Int? {
        var value = index + direction
        while chapters.indices.contains(value) {
            if !chapters[value].isVolume { return value }
            value += direction
        }
        return nil
    }

    private func nextReadableChapter(after index: Int) -> BookChapter? {
        var value = index + 1
        while chapters.indices.contains(value) {
            if !chapters[value].isVolume { return chapters[value] }
            value += 1
        }
        return nil
    }

    func resumePreloading() {
        guard isPreloadingEnabled, hasLoadedCurrentChapter, currentChapterError == nil,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let source else { return }
        schedulePreload(after: currentIndex, source: source)
    }

    func cancelPreloading() {
        preloadTask?.cancel()
        preloadTask = nil
        preloadKey = nil
    }

    private func schedulePreload(after index: Int, source: BookSource) {
        let count = settingsStore.settings.prefetchChapters
        let key = "\(book.bookUrl)|\(source.id)|\(index)|\(count)"
        guard key != preloadKey else { return }
        cancelPreloading()
        guard count > 0, index + 1 < chapters.count else { return }
        let jobs = ChapterCachePlanner.plan(chapters: chapters, startIndex: index + 1, limit: count)
        guard !jobs.isEmpty else { return }
        preloadKey = key
        preloadTask = Task(priority: .utility) { [book, contentCoordinator] in
            for job in jobs {
                guard !Task.isCancelled else { return }
                await contentCoordinator.prefetch(book: book, chapter: job.chapter, source: source, nextChapterURL: job.nextChapterURL)
            }
        }
    }

    private static func makeParagraphs(_ content: String) -> [ReaderParagraph] {
        var position = 0
        var output: [ReaderParagraph] = []
        for line in content.components(separatedBy: .newlines) {
            if !line.isEmpty { output.append(.init(id: position, text: line)) }
            position += line.utf16.count + 1
        }
        if output.isEmpty, !content.isEmpty { output.append(.init(id: 0, text: content)) }
        return output
    }

    private static func validIndex(_ requested: Int, chapters: [BookChapter]) -> Int {
        if chapters.indices.contains(requested), !chapters[requested].isVolume { return requested }
        return chapters.firstIndex(where: { !$0.isVolume }) ?? 0
    }
}
