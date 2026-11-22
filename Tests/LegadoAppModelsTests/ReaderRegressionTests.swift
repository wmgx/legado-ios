import Foundation
import Testing
import LegadoCore
@testable import LegadoAppModels

@MainActor
struct ReaderRegressionTests {
    @Test func fullWidthPunctuationSqueezesClosingMarks() {
        #expect(ReaderTextRules.spacing(after: "？", before: "”", previous: "吧", kern: 5, em: 26) == -8)
        #expect(ReaderTextRules.spacing(after: "”", before: "答", previous: "？", kern: 5, em: 25) == 5)
        #expect(ReaderTextRules.spacing(after: "，", before: "答", previous: "话", kern: 5, em: 26) == 5)
    }

    @Test func paragraphOpeningAndWesternWordSpacingKeepTheirShape() {
        #expect(ReaderTextRules.spacing(after: "“", before: "（", previous: "\n", kern: 5, em: 26) == 5)
        #expect(ReaderTextRules.spacing(after: "９", before: "５", previous: "第", kern: 5, em: 26) == 0)
        #expect(ReaderTextRules.spacing(after: "S", before: "w", previous: "用", kern: 5, em: 26) == 0)
        #expect(ReaderTextRules.displayText("前...言\n.......\n后记") == "前...言\n·······\n后记")
    }

    @Test func speechTimerUsesDeadlineAndFreezesWhilePaused() {
        let start = Date(timeIntervalSince1970: 0)
        var timer = ReaderSpeechTimer(.minutes(10), now: start, running: true)
        let stoppedOnPause = timer.update(now: start.addingTimeInterval(40.5), running: false, finishChapter: false)
        #expect(!stoppedOnPause)
        #expect(timer.secondsLeft == 560)
        let stoppedOnResume = timer.update(now: start.addingTimeInterval(120), running: true, finishChapter: false)
        #expect(!stoppedOnResume)
        let stoppedEarly = timer.update(now: start.addingTimeInterval(679), running: true, finishChapter: false)
        #expect(!stoppedEarly)
        #expect(timer.secondsLeft == 1)
        let stoppedAtDeadline = timer.update(now: start.addingTimeInterval(680), running: true, finishChapter: false)
        #expect(stoppedAtDeadline)
    }

    @Test func speechTimerStopsAtTheSelectedChapterBoundary() {
        let start = Date(timeIntervalSince1970: 0)
        var timer = ReaderSpeechTimer(.chapters(3), now: start, running: true)
        let stoppedAfterFirst = timer.chapterFinished(now: start, finishChapter: false)
        #expect(!stoppedAfterFirst)
        #expect(timer.chaptersLeft == 2)
        let stoppedAfterSecond = timer.chapterFinished(now: start, finishChapter: false)
        #expect(!stoppedAfterSecond)
        let stoppedAfterThird = timer.chapterFinished(now: start, finishChapter: false)
        #expect(stoppedAfterThird)

        timer = ReaderSpeechTimer(.customMinutes(1), now: start, running: true)
        let deadline = start.addingTimeInterval(60)
        let stoppedAtDeadline = timer.update(now: deadline, running: true, finishChapter: true)
        #expect(!stoppedAtDeadline)
        #expect(timer.stopsAfterChapter)
        let stoppedAtChapterEnd = timer.chapterFinished(now: deadline.addingTimeInterval(30), finishChapter: true)
        #expect(stoppedAtChapterEnd)
    }

    @Test func downloadQueueRoundTripsAndOnlyRestartsActiveRecords() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = BookDownloadQueue(url: root.appendingPathComponent("queue.json"))
        let books = ["active", "paused"].map { Book(bookUrl: $0, name: $0, origin: "source") }
        let source = BookSource(bookSourceUrl: "source", bookSourceName: "源")
        let records = books.map { book in
            BookDownloadRecord(bookURL: book.bookUrl, name: book.name, sourceID: source.id,
                               jobs: [.init(chapter: .init(url: book.bookUrl, title: "第一章",
                                                           bookUrl: book.bookUrl, index: 0), nextChapterURL: "next")],
                               stage: book.bookUrl == "active" ? .downloading : .paused)
        }
        queue.save(records)
        #expect(queue.load() == records)

        let loader = DownloadRetryLoader()
        let cache = ChapterContentCache(directory: root.appendingPathComponent("cache"))
        try await cache.save(.init(bookURL: "active", chapterURL: "active", content: "正文", sourceID: source.id),
                             downloaded: true)
        let model = BookDownloadModel(loader: loader, cache: cache, queue: queue)
        await model.restore(books: books, source: { _ in source }, book: { url in books.first { $0.bookUrl == url } })
        model.foreground()
        let active = try #require(model.tasks["active"])
        await active.value
        #expect(model.progress["active"]?.succeeded == ["active"])
        #expect(model.progress["paused"]?.stage == .paused)
        #expect(await loader.calls(for: "active") == 0)
        #expect(await loader.calls(for: "paused") == 0)
    }

    @Test func downloadsTrackFailuresAndRetryOnlyUnfinishedChapters() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ChapterContentCache(directory: root)
        let loader = DownloadRetryLoader()
        let model = BookDownloadModel(loader: loader, cache: cache)
        let book = Book(bookUrl: "download-book", name: "书", origin: "source")
        var chapters = (0..<4).map { BookChapter(url: "d\($0)", title: "章\($0)", bookUrl: book.bookUrl, index: $0) }
        chapters[1].isVolume = true
        model.start(book: book, source: .init(bookSourceUrl: "source", bookSourceName: "源"),
                    jobs: ChapterCachePlanner.plan(chapters: chapters, startIndex: 0))
        await model.tasks[book.bookUrl]?.value
        #expect(model.progress[book.bookUrl]?.total == 3)
        #expect(model.progress[book.bookUrl]?.succeeded.count == 2)
        #expect(model.progress[book.bookUrl]?.failures.count == 1)
        #expect(try await cache.load(bookURL: book.bookUrl, chapterURL: "d2") == nil)
        model.resume(book.bookUrl)
        await model.tasks[book.bookUrl]?.value
        #expect(model.progress[book.bookUrl]?.succeeded.count == 3)
        #expect(model.progress[book.bookUrl]?.failures.isEmpty == true)
        #expect(try await cache.downloadedStatistics().entries == 3)
        #expect(await loader.calls(for: "d0") == 1)
        #expect(await loader.calls(for: "d2") == 2)
    }

    @Test func preparedPagedChaptersSwitchSynchronouslyAndReuseThePreviousBody() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Book(bookUrl: "prepared-book", name: "书", origin: "source")
        let chapters = (0..<3).map { BookChapter(url: "prepared-\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let loader = TrackingPreloadReaderLoader()
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 1,
                                    source: .init(bookSourceUrl: book.origin, bookSourceName: "源"),
                                    service: loader, cache: .init(directory: directory))
        await model.load(rules: [], prefetchNextChapter: false)
        await model.loadAdjacentChapters(rules: [])
        #expect(model.isPreviousWindowReady && model.isContinuationWindowReady)
        model.goNext()
        #expect(model.currentIndex == 2 && model.content == "正文2")
        #expect(model.hasLoadedCurrentChapter && !model.isLoading)
        await model.load(rules: [], prefetchNextChapter: false)
        model.goPrevious(position: Int.max)
        #expect(model.currentIndex == 1 && model.content == "正文1")
        #expect(model.requestedPosition == Int.max)
        #expect(model.hasLoadedCurrentChapter && !model.isLoading)
        await model.loadAdjacentChapters(rules: [])
        model.goPrevious(position: Int.max)
        #expect(model.currentIndex == 0 && model.content == "正文0")
        #expect(model.hasLoadedCurrentChapter && !model.isLoading)
        #expect(await loader.indices().count == 3)
    }

    @Test func preparedPagedChapterFailuresRemainVisibleAfterSwitchingInEitherDirection() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Book(bookUrl: "prepared-failure", name: "书", origin: "source")
        let chapters = (0..<2).map { BookChapter(url: "failed-\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: book.origin, bookSourceName: "源"),
                                    service: RecoveringReaderLoader(partialBody: "仅第一页"), cache: .init(directory: directory))
        await model.load(rules: [], prefetchNextChapter: false)
        await model.loadAdjacentChapters(rules: [])
        model.goNext()
        #expect(model.content == "仅第一页")
        #expect(model.currentChapterError == "HTTP 403：正文访问失败")
        model.goPrevious(position: Int.max)
        #expect(model.content == "仅第一页")
        #expect(model.currentChapterError == "HTTP 403：正文访问失败")
    }

    @Test func cachedChaptersMaintainTenReadableChaptersAheadInPagedAndScrollReading() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "legado.prefetch.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ApplicationSettingsStore(defaults: defaults)
        var value = ApplicationSettings()
        value.prefetchChapters = 10
        try settings.save(value)
        let cache = ChapterContentCache(directory: directory)
        let book = Book(bookUrl: "preload-book", name: "预加载测试", origin: "preload-source")
        var chapters = (0..<15).map { BookChapter(url: "preload-\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        chapters[4].isVolume = true
        try await cache.save(.init(bookURL: book.bookUrl, chapterURL: chapters[0].url, content: "已缓存的当前章", sourceID: book.origin))
        let loader = TrackingPreloadReaderLoader()
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: book.origin, bookSourceName: "源"),
                                    service: loader, cache: cache, settingsStore: settings)
        defer { model.cancelPreloading() }

        await model.load(rules: [])
        #expect(model.loadedFromCache)
        await model.preloadTask?.value
        #expect(await loader.indices() == [1, 2, 3, 5, 6, 7, 8, 9, 10, 11])
        for index in [1, 2, 3, 5, 6, 7, 8, 9, 10, 11] {
            #expect(try await cache.load(bookURL: book.bookUrl, chapterURL: chapters[index].url) != nil)
        }
        #expect(try await cache.load(bookURL: book.bookUrl, chapterURL: chapters[12].url) == nil)

        model.goNext()
        await model.load(rules: [])
        #expect(model.loadedFromCache)
        await model.preloadTask?.value
        #expect(await loader.indices() == [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12])

        await model.prepareContinuousReading(rules: [])
        #expect(model.updateContinuousPosition(chapter: 2))
        await model.preloadTask?.value
        #expect(await loader.indices() == [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13])
        #expect(try await cache.load(bookURL: book.bookUrl, chapterURL: chapters[14].url) == nil)

        model.select(index: 13)
        await model.load(rules: [])
        await model.preloadTask?.value
        #expect(await loader.indices() == [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
        #expect(model.currentIndex == 13)
    }

    @Test func disabledPreloadingDoesNotRequestLaterChapters() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "legado.prefetch.off.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ApplicationSettingsStore(defaults: defaults)
        var value = ApplicationSettings()
        value.prefetchChapters = 0
        try settings.save(value)
        let book = Book(bookUrl: "off-book", name: "书", origin: "source")
        let chapters = (0..<3).map { BookChapter(url: "off-\($0)", title: "章", bookUrl: book.bookUrl, index: $0) }
        let loader = TrackingPreloadReaderLoader()
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: book.origin, bookSourceName: "源"),
                                    service: loader, cache: .init(directory: directory), settingsStore: settings)
        await model.load(rules: [])
        #expect(model.preloadTask == nil)
        #expect(await loader.indices() == [0])
    }

    @Test func partialContentKeepsFailureVisibleAcrossContinuousChapters() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Book(bookUrl: "book", name: "书", origin: "source")
        let chapters = (0..<3).map { BookChapter(url: "chapter\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let loader = RecoveringReaderLoader(partialBody: "只有第一页")
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: "source", bookSourceName: "源"), service: loader,
                                    cache: .init(directory: directory))
        await model.load(rules: [], prefetchNextChapter: false)
        #expect(model.content == "只有第一页")
        #expect(model.currentChapterError != nil)
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.allSatisfy { $0.error != nil })
        model.updateContinuousPosition(chapter: 1)
        #expect(model.currentChapterError != nil)
        await loader.recover()
        await model.retryContinuousChapter(index: 1, rules: [])
        #expect(model.currentChapterError == nil)
        #expect(model.content == "恢复正文1")
    }

    @Test func togglingPurificationInvalidatesInFlightLoadAndKeepsNewSettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Book(bookUrl: "book", name: "书", origin: "source")
        let chapter = BookChapter(url: "chapter", title: "第一章", bookUrl: book.bookUrl, index: 0)
        let loader = PurificationRaceLoader()
        let model = ReaderViewModel(book: book, chapters: [chapter], initialIndex: 0,
                                    source: .init(bookSourceUrl: "source", bookSourceName: "源"), service: loader,
                                    cache: .init(directory: directory))
        let rule = ReplaceRule(id: 1, name: "净化", pattern: "广告", replacement: "")
        let oldLoad = Task { await model.load(rules: [rule], prefetchNextChapter: false) }
        await loader.waitForRequest()
        let generation = model.chapterLoadGeneration

        model.toggleReplaceRules()
        #expect(model.chapterLoadGeneration > generation)
        #expect(!model.isLoading)
        // A raw chapter request may be shared or cached across generations.
        // Its late result must not restore the old purification settings.
        await loader.finish()
        await oldLoad.value
        #expect(model.content.isEmpty)
        #expect(!model.hasLoadedCurrentChapter)
        await model.load(rules: [rule], prefetchNextChapter: false)

        #expect(!model.usesReplaceRules)
        #expect(model.content == "广告旧正文")
    }

    @Test func failedContinuousChapterPreservesReasonAndRetryFetchesFreshBody() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChapterContentCache(directory: directory)
        let loader = RecoveringReaderLoader()
        let book = Book(bookUrl: "book", name: "书", origin: "source")
        let chapters = (0..<3).map { BookChapter(url: "chapter\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: book.origin, bookSourceName: "源"), service: loader, cache: cache)
        await model.load(rules: [], prefetchNextChapter: false)
        #expect(model.currentChapterError == "HTTP 403：正文访问失败")
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.allSatisfy { $0.error == "HTTP 403：正文访问失败" })
        model.updateContinuousPosition(chapter: 1)
        #expect(model.currentChapterError == "HTTP 403：正文访问失败")
        let revision = model.scrollRevision
        try await cache.save(.init(bookURL: book.bookUrl, chapterURL: chapters[1].url, content: "旧缓存正文", sourceID: book.origin))
        await loader.recover()
        await model.retryContinuousChapter(index: 1, rules: [])
        #expect(model.currentChapterError == nil)
        #expect(model.content == "恢复正文1")
        #expect(model.scrollChapters.first(where: { $0.id == 1 })?.error == nil)
        #expect(model.currentIndex == 1)
        #expect(model.scrollRevision == revision)
        #expect(model.scrollRetries.isEmpty)
    }

    @Test func switchedReaderUsesVerifiedBodyWithoutRepeatingTheRequestAndCachesIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChapterContentCache(directory: directory)
        let loader = RecoveringReaderLoader()
        let book = Book(bookUrl: "book", name: "书", origin: "old")
        let chapters = [BookChapter(url: "chapter", title: "第一章", bookUrl: book.bookUrl, index: 0)]
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: "old", bookSourceName: "旧源"), service: loader, cache: cache)
        var replacement = book
        replacement.origin = "new"
        replacement.durChapterPos = 2
        await model.applyVerifiedSourceSwitch(.init(book: replacement, chapters: chapters, exactChapterMatch: true,
                                      verifiedContent: .init(content: "已验证的正文")),
                                source: .init(bookSourceUrl: "new", bookSourceName: "新源"), rules: [])
        #expect(model.hasLoadedCurrentChapter)
        #expect(model.content == "已验证的正文")
        #expect(model.scrollChapters.first?.content == "已验证的正文")
        await model.load(rules: [], prefetchNextChapter: false)
        #expect(model.currentChapterError == nil)
        #expect(model.requestedPosition == 2)
        #expect(await loader.calls == 0)
        let cached = try #require(try await cache.load(bookURL: book.bookUrl, chapterURL: chapters[0].url))
        #expect(cached.content == "已验证的正文")
        #expect(cached.sourceID == "new")
    }

    @Test func sameURLSourceSwitchFetchesReplacementInsteadOfOldCachedBody() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChapterContentCache(directory: directory)
        let book = Book(bookUrl: "shared-book", name: "书", origin: "old-source")
        let chapters = (0..<2).map { BookChapter(url: "shared-\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: "old-source", bookSourceName: "旧源"),
                                    service: SourceAwareReaderLoader(), cache: cache)
        await model.load(rules: [], prefetchNextChapter: false)
        await model.prepareContinuousReading(rules: [])
        #expect(model.content == "old-source正文0")
        var replacement = book
        replacement.origin = "new-source"
        model.applySourceSwitch(.init(book: replacement, chapters: chapters, exactChapterMatch: true),
                                source: .init(bookSourceUrl: "new-source", bookSourceName: "新源"))
        await model.load(rules: [], prefetchNextChapter: false)
        #expect(model.content == "new-source正文0")
        #expect(!model.loadedFromCache)
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.allSatisfy { $0.content.contains("new-source") })
        try await cache.save(.init(bookURL: book.bookUrl, chapterURL: chapters[1].url,
                                   content: "迟到的旧源缓存", sourceID: "old-source"))
        model.select(index: 1)
        await model.load(rules: [], prefetchNextChapter: false)
        #expect(model.content == "new-source正文1")
        #expect(!model.loadedFromCache)
    }

    @Test func sourceSwitchReplacesDirectoryBodyAndScrollWindowAtMappedPosition() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldBook = Book(bookUrl: "old-book", name: "书", origin: "old-source")
        let oldChapters = (0..<3).map { BookChapter(url: "old-\($0)", title: "旧\($0)", bookUrl: oldBook.bookUrl, index: $0) }
        let model = ReaderViewModel(book: oldBook, chapters: oldChapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: "old-source", bookSourceName: "旧源"),
                                    service: SourceAwareReaderLoader(), cache: .init(directory: directory))
        await model.load(rules: [], prefetchNextChapter: false)
        await model.prepareContinuousReading(rules: [])
        model.updateContinuousPosition(chapter: 1)
        let current = model.bookForSourceSwitch(position: 4)
        #expect(current.durChapterIndex == 1)
        #expect(current.durChapterTitle == "旧1")
        #expect(current.durChapterPos == 4)
        let generation = model.chapterLoadGeneration
        var newBook = Book(bookUrl: "new-book", name: "书", origin: "new-source")
        newBook.durChapterIndex = 2
        newBook.durChapterPos = 4
        let newChapters = (0..<4).map { BookChapter(url: "new-\($0)", title: "新\($0)", bookUrl: newBook.bookUrl, index: $0) }
        model.applySourceSwitch(.init(book: newBook, chapters: newChapters, exactChapterMatch: true),
                                source: .init(bookSourceUrl: "new-source", bookSourceName: "新源"))
        #expect(model.book.origin == "new-source")
        #expect(model.chapters == newChapters)
        #expect(model.currentIndex == 2)
        #expect(model.requestedPosition == 4)
        #expect(model.content.isEmpty)
        #expect(model.scrollChapters.isEmpty)
        #expect(model.chapterLoadGeneration > generation)
        await model.load(rules: [], prefetchNextChapter: false)
        #expect(model.content == "new-source正文2")
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.allSatisfy { $0.content.contains("new-source") })
    }

    @Test func localBookshelfLoadProvidesBookAndDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "本地书.txt")
        try "第一章 开始\n正文\n第二章 继续\n后续正文".write(to: file, atomically: true, encoding: .utf8)
        let imported = try LocalBookService().importTextFile(at: file, into: directory.appending(path: "books"))
        let model = BookshelfReadViewModel(updateCoordinator: .init(repository: InMemoryBookChapterRepository()))

        await model.load(book: imported.book, source: nil)

        #expect(!model.chapters.isEmpty)
        #expect(model.resolvedBook == imported.book)
        #expect(!model.isLoading)
        #expect(model.errorMessage == nil)
    }

    @Test func selectingSameChapterRestartsLoadAtRequestedPosition() async {
        let book = Book(bookUrl: "demo://book", name: "书")
        let chapters = [BookChapter(url: "demo://1", title: "第一章", bookUrl: book.bookUrl, index: 0)]
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 0, content: "正文第一段\n正文第二段")
        let generation = model.chapterLoadGeneration

        model.select(index: 0, position: 6)
        #expect(model.currentIndex == 0)
        #expect(model.chapterLoadGeneration != generation)
        await model.load(rules: [])

        #expect(model.hasLoadedCurrentChapter)
        #expect(!model.content.isEmpty)
        #expect(model.requestedPosition == 6)
        #expect(!model.isLoading)
    }

    @Test func previousChapterEndPositionCannotOverflowRenderedOffset() async {
        let book = Book(bookUrl: "demo://book", name: "书")
        let chapters = (0..<2).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: "正文内容")
        model.goPrevious(position: Int.max)
        await model.load(rules: [])
        let prefix = model.title.utf16.count + 1
        let renderedLength = prefix + model.content.utf16.count

        #expect(ReaderPositionResolver.renderedLocation(
            position: model.requestedPosition, prefixLength: prefix, renderedLength: renderedLength
        ) == renderedLength - 1)
        #expect(ReaderPositionResolver.renderedLocation(position: 2, prefixLength: 4, renderedLength: 20) == 6)
        #expect(ReaderPositionResolver.renderedLocation(position: Int.max, prefixLength: Int.max, renderedLength: 0) == 0)
        let ranges = [NSRange(location: 0, length: 4), NSRange(location: 4, length: 4), NSRange(location: 8, length: 4)]
        #expect(ReaderPositionResolver.chapterPosition(fraction: 0.5, text: "十二三四五六七八九十末尾", pageRanges: ranges) == 4)
        #expect(ReaderPositionResolver.chapterPosition(fraction: 1, text: "十二三四五六七八九十末尾", pageRanges: ranges) == 8)
        #expect(ReaderPositionResolver.chapterPosition(fraction: 0.5, text: "👨‍👩‍👧‍👦", pageRanges: []) == 0)
    }

    @Test func enteringScrollModePreparesContinuationWithoutChangingCurrentChapter() async {
        let book = Book(bookUrl: "demo://scroll", name: "书")
        let chapters = (0..<3).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: "章节正文")
        await model.load(rules: [])
        #expect(!model.hasContinuationWindow)

        await model.loadAdjacentChapters(rules: [])

        #expect(model.currentIndex == 1)
        #expect(model.isPreviousWindowReady)
        #expect(model.isContinuationWindowReady)
        let generation = model.chapterLoadGeneration
        model.promoteContinuation(position: 2)
        #expect(model.currentIndex == 2)
        #expect(model.chapterLoadGeneration != generation)
        #expect(model.requestedPosition == 2)
        #expect(!model.content.isEmpty)
    }

    @Test func bookmarkPrefersChapterTitleAfterDirectoryReordering() {
        let chapters = [
            BookChapter(url: "notice", title: "前言", bookUrl: "book", index: 0),
            BookChapter(url: "first", title: "第一章", bookUrl: "book", index: 1),
            BookChapter(url: "second", title: "第二章", bookUrl: "book", index: 2)
        ]
        var bookmark = Bookmark(time: 1, bookName: "书")
        bookmark.chapterIndex = 1
        bookmark.chapterName = "第二章"
        #expect(bookmark.resolvedChapterIndex(in: chapters) == 2)
        bookmark.chapterName = "旧标题"
        #expect(bookmark.resolvedChapterIndex(in: chapters) == 1)
        bookmark.chapterIndex = 99
        #expect(bookmark.resolvedChapterIndex(in: chapters) == nil)
    }

    @Test func bookmarkSelectionUsesSavedPositionAndCurrentPageAfterReopening() {
        let book = Book(bookUrl: "demo://bookmarks", name: "书", author: "作者")
        let chapters = (0..<2).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        var saved = Bookmark(time: 1, bookName: book.name, bookAuthor: book.author)
        saved.chapterIndex = 0
        saved.chapterName = chapters[0].title
        saved.chapterPosition = 40
        var otherBook = saved
        otherBook.bookAuthor = "其他作者"
        var otherChapter = saved
        otherChapter.chapterIndex = 1
        otherChapter.chapterName = chapters[1].title
        let bookmarks = [saved, otherBook, otherChapter]
        let reopened = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 0, content: "正文")

        #expect(reopened.bookmarks(at: 40, in: bookmarks) == [saved])
        #expect(reopened.bookmarks(at: 0, in: bookmarks, pageRange: NSRange(location: 0, length: 80)) == [saved])
        #expect(reopened.bookmarks(at: 80, in: bookmarks, pageRange: NSRange(location: 80, length: 80)).isEmpty)
        #expect(reopened.bookmarks(at: 41, in: bookmarks).isEmpty)
        #expect(reopened.bookmarks(at: 40, in: []).isEmpty)
        reopened.select(index: 1)
        #expect(reopened.bookmarks(at: 40, in: bookmarks) == [otherChapter])
    }

    @Test func continuousReadingExtendsPastThreeChaptersWithoutNavigating() async {
        let book = Book(bookUrl: "demo://continuous", name: "书")
        let chapters = (0..<20).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 5, content: "很短的正文👨‍👩‍👧‍👦")
        let generation = model.chapterLoadGeneration
        await model.prepareContinuousReading(rules: [])
        for _ in 0..<4 { await model.extendContinuousReading(direction: 1, rules: []) }

        #expect(model.scrollChapters.map(\.id) == Array(3...15))
        #expect(model.currentIndex == 5)
        #expect(model.chapterLoadGeneration == generation)
        let revision = model.scrollRevision
        #expect(model.updateContinuousPosition(chapter: 10))
        #expect(model.currentIndex == 10)
        #expect(model.title == chapters[10].title)
        #expect(model.chapterLoadGeneration == generation)
        #expect(model.scrollRevision == revision)
        #expect(model.scrollChapters.count == 13)
        #expect(model.updateContinuousPosition(chapter: 4))
        #expect(model.currentIndex == 4)
    }

    @Test func continuousReadingSkipsVolumesAndReloadsRecycledChaptersInOrder() async {
        let book = Book(bookUrl: "demo://volumes", name: "书")
        var chapters = (0..<16).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        chapters[3].isVolume = true
        chapters[7].isVolume = true
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 5, content: "正文")
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.map(\.id) == [2, 4, 5, 6, 8])
        model.retainContinuousChapters([5, 6, 8])
        await model.extendContinuousReading(direction: -1, rules: [])
        #expect(model.scrollChapters.map(\.id) == [2, 4, 5, 6, 8])
        #expect(Set(model.scrollChapters.map(\.id)).count == model.scrollChapters.count)
    }

    @Test func explicitNavigationResetsContinuousSessionAndKeepsRequestedOffset() async {
        let book = Book(bookUrl: "demo://jump", name: "书")
        let chapters = (0..<10).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: "第一段\n第二段")
        await model.prepareContinuousReading(rules: [])
        let revision = model.scrollRevision
        model.select(index: 7, position: 4)
        #expect(model.scrollChapters.isEmpty)
        #expect(model.scrollRevision != revision)
        await model.load(rules: [])
        await model.prepareContinuousReading(rules: [])
        #expect(model.currentIndex == 7)
        #expect(model.requestedPosition == 4)
        #expect(model.scrollChapters.map(\.id) == Array(5...9))
    }

    @Test func failedContinuousChapterCanBeRetriedWithoutMovingTheViewport() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "retry.txt")
        try "原始正文".write(to: file, atomically: true, encoding: .utf8)
        var book = Book(bookUrl: file.absoluteString, name: "书")
        book.charset = "UTF-8"
        let chapters = (0..<2).map { BookChapter(url: "local:\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0)
        await model.load(rules: [])
        try FileManager.default.removeItem(at: file)
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.last?.error != nil)
        let revision = model.scrollRevision
        try "恢复后的正文".write(to: file, atomically: true, encoding: .utf8)
        await model.retryContinuousChapter(index: 1, rules: [])
        #expect(model.scrollChapters.last?.error == nil)
        #expect(model.scrollChapters.last?.content.contains("恢复后的正文") == true)
        #expect(model.currentIndex == 0)
        #expect(model.scrollRevision == revision)
    }

    @Test func genuinelyEmptyChaptersDoNotBecomeFailuresOrArtificialBlankScreens() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "empty.txt")
        try "正文".write(to: file, atomically: true, encoding: .utf8)
        var book = Book(bookUrl: file.absoluteString, name: "书")
        book.charset = "UTF-8"
        var chapters = (0..<2).map { BookChapter(url: "local:\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        chapters[1].start = 0
        chapters[1].end = 0
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0)
        await model.load(rules: [])
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.last?.content == "")
        #expect(model.scrollChapters.last?.error == nil)
    }

    @Test func aLatePrefetchCannotRestoreAnOldScrollSessionAfterDirectoryNavigation() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChapterContentCache(directory: directory)
        let book = Book(bookUrl: "https://test.invalid/book", name: "书")
        let chapters = (0..<6).map { BookChapter(url: "https://test.invalid/\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        try await cache.save(.init(bookURL: book.bookUrl, chapterURL: chapters[0].url, content: "缓存正文"))
        let loader = SuspendedReaderChapterLoader()
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0,
                                    source: .init(bookSourceUrl: "https://test.invalid", bookSourceName: "测试源"),
                                    service: loader, cache: cache)
        await model.load(rules: [])
        let prefetch = Task { await model.prepareContinuousReading(rules: []) }
        await loader.waitUntilSuspended()
        model.select(index: 4, position: 2)
        await model.load(rules: [])
        await loader.release()
        await prefetch.value
        #expect(model.currentIndex == 4)
        #expect(model.requestedPosition == 2)
        #expect(model.content == "正文4")
        #expect(model.scrollChapters.isEmpty)
        #expect(!model.isLoadingScrollAhead)
    }
}

private actor RecoveringReaderLoader: ChapterContentLoading {
    var calls = 0
    private var recovered = false
    private let partialBody: String
    init(partialBody: String = "") { self.partialBody = partialBody }
    func recover() { recovered = true }
    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        calls += 1
        if recovered { return .init(content: "恢复正文\(chapter.index)") }
        return .init(content: partialBody, diagnostics: [.init(severity: .error, code: "content.request", message: "HTTP 403：正文访问失败", rule: chapter.url)])
    }
}

private actor PurificationRaceLoader: ChapterContentLoading {
    private var pending: CheckedContinuation<ChapterContentReport, Never>?
    private var calls = 0
    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        calls += 1
        if calls > 1 { return .init(content: "广告新正文") }
        return await withCheckedContinuation { pending = $0 }
    }
    func waitForRequest() async { while pending == nil { await Task.yield() } }
    func finish() { pending?.resume(returning: .init(content: "广告旧正文")); pending = nil }
}

private struct SourceAwareReaderLoader: ChapterContentLoading {
    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        .init(title: chapter.title, content: source.id + "正文\(chapter.index)")
    }
}

private actor SuspendedReaderChapterLoader: ChapterContentLoading {
    private var pending: CheckedContinuation<ChapterContentReport, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        guard chapter.index == 1 else { return .init(title: chapter.title, content: "正文\(chapter.index)") }
        return await withCheckedContinuation { continuation in
            pending = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilSuspended() async {
        if pending != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        pending?.resume(returning: .init(title: "旧章节", content: "迟到的正文"))
        pending = nil
    }
}

private actor TrackingPreloadReaderLoader: ChapterContentLoading {
    private var requests: [Int] = []
    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        requests.append(chapter.index)
        return .init(title: chapter.title, content: "正文\(chapter.index)")
    }
    func indices() -> [Int] { requests }
}

private actor DownloadRetryLoader: ChapterContentLoading {
    private var counts: [String: Int] = [:]
    func calls(for url: String) -> Int { counts[url, default: 0] }
    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        counts[chapter.url, default: 0] += 1
        if chapter.url == "d2", counts[chapter.url] == 1 {
            return .init(content: "部分正文", diagnostics: [.init(severity: .error, code: "test.failed", message: "下载失败", rule: chapter.url)])
        }
        return .init(content: "完整正文")
    }
}

@MainActor
struct SpeechProgressAndRetryTests {
    @Test func chapterTimeAndSentencePosition() {
        var progress = ReaderSpeechProgress()
        progress.chapter = "第一句。第二句！第三句"
        progress.segmentStart = 4
        #expect(progress.duration == 11 / 4.5)
        #expect(progress.elapsed(segmentSeconds: 0.5) == 4 / 4.5 + 0.5)
        #expect(progress.sentenceStart(seconds: 6 / 4.5) == 4)
    }

    @Test func chapterEndClampsToLastSentence() {
        var progress = ReaderSpeechProgress()
        progress.chapter = "第一句。\n 最后一句！”\n"
        #expect(progress.elapsed(segmentSeconds: 100) == progress.duration)
        #expect(progress.sentenceStart(seconds: 100) == 6)
    }

    @Test func retriesTransientFailuresBeforeSuccess() async throws {
        var waits: [UInt64] = []
        let result = try await ReaderSpeechBuffer.retry(sleep: { waits.append($0) }) {
            guard waits.count == 2 else { throw URLError(.timedOut) }
            return true
        }
        #expect(result && waits == [1, 2])
    }

    @Test func pausesAfterThreeRetries() async {
        var waits: [UInt64] = []
        do {
            try await ReaderSpeechBuffer.retry(sleep: { waits.append($0) }) { throw HTTPClientError.statusCode(503) }
            Issue.record("Expected exhausted retries")
        } catch let failure as ReaderSpeechBuffer.Exhausted {
            #expect(failure.code == 503)
            #expect(waits == [1, 2, 4])
        } catch { Issue.record("Unexpected error: \(error)") }
    }
}

extension ReaderRegressionTests {
    @Test func chineseConversionPreservesEveryOffset() {
        let presentation = ReaderChapterPresentation()
        let original = "這裡的頭髮👩🏽‍💻"
        let converted = presentation.convert(original, mode: 1)
        #expect(converted == "这里的头发👩🏽‍💻")
        #expect(converted.map { String($0).utf16.count } == original.map { String($0).utf16.count })
        #expect(presentation.convert("后来", mode: 2) == "後來")
    }

    @Test func conversionKeepsOriginalWhenUTF16LengthChanges() {
        #expect(ReaderChapterPresentation.preservingLength("𠀀", "一") == "𠀀")
    }

    private func volumeChapters() -> [BookChapter] {
        ["卷一", "甲", "乙", "卷二", "丙"].enumerated().map { index, title in
            var chapter = BookChapter(url: String(index), title: title, bookUrl: "book", index: index)
            chapter.isVolume = index == 0 || index == 3
            return chapter
        }
    }

    @Test func reverseVolumesKeepHeadingsAboveTheirChapters() {
        let chapters = volumeChapters()
        let volumes = ChapterVolumes(chapters)
        #expect(volumes.rows(descending: true, collapsed: [chapters[3].id], ignoresCollapse: false).map(\.title)
                == ["卷二", "卷一", "乙", "甲"])
    }

    @Test func searchIncludesChaptersInCollapsedVolumes() {
        let chapters = volumeChapters()
        #expect(ChapterVolumes(chapters).rows(descending: false, collapsed: [chapters[0].id], ignoresCollapse: true) == chapters)
    }
}

extension ReaderRegressionTests {
    @Test func speechClutterRetainsOriginalOffsets() {
        let text = "第１章：重逢\n——***\n他读到abc.com，再抬起头。\n求月票、推荐票！\n（本章完）\nＰＳ：多谢。\n明天见。"
        var progress = ReaderSpeechProgress()
        progress.prepare(text, title: "第1章 重逢", enabled: true)
        let plan = progress.clutter
        let resumed = (text as NSString).range(of: "，再抬起头。").location
        #expect(progress.sentenceStart(seconds: 4 / progress.cps) == resumed)
        #expect(progress.duration == Double("他读到，再抬起头。\n".count) / progress.cps)
        #expect(plan.matches.map(\.rule) == ["f", "a", "b", "d", "e", "c", "c"])
        #expect(plan.retained.map { (text as NSString).substring(with: $0) } == ["他读到", "，再抬起头。\n"])
    }

    @Test func speechClutterPreservesNarrativeAndSingleKeyword() {
        let text = "他感谢了月下老人。\n她在订阅号上读到一句 PS：雨停了。"
        let plan = SpeechClutter(text, title: "雨后", enabled: true)
        #expect(plan.matches.isEmpty)
        #expect(plan.retained == [NSRange(location: 0, length: text.utf16.count)])
    }
}
