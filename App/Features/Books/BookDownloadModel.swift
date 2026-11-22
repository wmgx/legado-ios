import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if SWIFT_PACKAGE
import LegadoCore
#endif

@MainActor
final class BookDownloadModel: ObservableObject {
    static let shared = BookDownloadModel(queue: .live)

    @Published private(set) var progress: [String: BookDownloadRecord] = [:]
    @Published private(set) var cachedURLs: [String: Set<String>] = [:]
    let cache: ChapterContentCache
    let coordinator: ChapterContentCoordinator
    private let queue: BookDownloadQueue?
    private(set) var tasks: [String: Task<Void, Never>] = [:]
    private var runs: [String: UUID] = [:]
    private var requests: [String: (Book, BookSource)] = [:]
    private var resolve: ((BookDownloadRecord) -> (Book?, BookSource?))?
    private var restoring = false
    private var restored = false
    private var unsavedResults = 0
    #if canImport(UIKit)
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    #endif

    init(loader: any ChapterContentLoading = NetworkBookService(), cache: ChapterContentCache = .live(),
         queue: BookDownloadQueue? = nil) {
        self.cache = cache
        self.queue = queue
        coordinator = .init(loader: loader, cache: cache)
    }

    var activeCount: Int { progress.values.filter { $0.stage.continuesAutomatically }.count }

    func restore(books: [Book], source: @escaping (String) -> BookSource?, book: @escaping (String) -> Book?) async {
        guard !restoring, !restored else { return }
        restoring = true
        defer { restoring = false }
        resolve = { record in (book(record.bookURL), source(record.sourceID)) }
        let shelfURLs = Set(books.map(\.bookUrl))
        let records = queue?.load() ?? []
        var restoredRecords: [String: BookDownloadRecord] = [:]
        let cutoff = Self.finishedCutoff
        for var record in records where shelfURLs.contains(record.bookURL) {
            if record.stage == .finished {
                guard record.updatedAt >= cutoff else { continue }
            } else {
                record = await recoveringDownloads(for: record)
            }
            restoredRecords[record.bookURL] = record
        }
        guard !restored else { return }
        progress.merge(restoredRecords.filter { book($0.key) != nil }) { current, _ in current }
        restored = true
        for record in Array(progress.values) where record.stage != .finished && source(record.sourceID)?.enabled != true {
            markSourceUnavailable(record.bookURL)
        }
        if !records.isEmpty || !progress.isEmpty { save() }
    }

    func refresh(book: Book) async {
        if let urls = try? await cache.cachedChapterURLs(bookURL: book.bookUrl, sourceID: book.origin, downloadedOnly: true) {
            cachedURLs[book.bookUrl] = urls
        }
    }

    func start(book: Book, source: BookSource, jobs: [ChapterCacheJob]) {
        guard !jobs.isEmpty else { return }
        stop(book.bookUrl)
        requests[book.bookUrl] = (book, source)
        progress[book.bookUrl] = .init(bookURL: book.bookUrl, name: book.name, sourceID: source.id,
                                     jobs: jobs.map { .init(chapter: $0.chapter, nextChapterURL: $0.nextChapterURL) })
        resume(book.bookUrl)
    }

    func pause(_ bookURL: String) {
        guard progress[bookURL]?.stage.continuesAutomatically == true else { return }
        stop(bookURL)
        progress[bookURL]?.stage = .paused
        progress[bookURL]?.updatedAt = Date()
        save()
        endBackgroundTaskIfIdle()
    }

    func pauseAll() {
        for record in Array(progress.values) where record.stage.continuesAutomatically { pause(record.bookURL) }
    }

    func resumeAll() {
        for record in Array(progress.values) where record.stage == .paused || record.stage == .waiting {
            resume(record.bookURL)
        }
    }

    func remove(_ bookURL: String) {
        guard progress[bookURL] != nil else { return }
        stop(bookURL)
        progress[bookURL] = nil
        requests[bookURL] = nil
        save()
        endBackgroundTaskIfIdle()
    }

    func clearFinished() {
        for record in Array(progress.values) where record.stage == .finished { remove(record.bookURL) }
    }

    func reset() {
        for bookURL in Array(tasks.keys) { stop(bookURL) }
        progress = [:]
        cachedURLs = [:]
        requests = [:]
        if restoring { restored = true }
        queue?.save([])
        endBackgroundTaskIfIdle()
    }

    func foreground() {
        if activeCount > 0 {
            BookDownloadQueue.logger.info("Foreground with \(self.progress.values.filter { $0.stage.continuesAutomatically }.reduce(0) { $0 + $1.succeeded.count }) completed chapters in active tasks")
        }
        pruneFinished()
        for record in Array(progress.values) where record.stage.continuesAutomatically && tasks[record.bookURL] == nil {
            resume(record.bookURL)
        }
        endBackgroundTask()
    }

    func background() {
        if activeCount > 0 {
            BookDownloadQueue.logger.info("Background with \(self.progress.values.filter { $0.stage.continuesAutomatically }.reduce(0) { $0 + $1.succeeded.count }) completed chapters in active tasks")
        }
        #if canImport(UIKit)
        if !tasks.isEmpty, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "chapter-download") { [weak self] in
                MainActor.assumeIsolated { self?.expireBackgroundTask() }
            }
        }
        #endif
        save()
    }

    private func expireBackgroundTask() {
        for bookURL in Array(tasks.keys) {
            // Cancelling the download loop leaves the coordinator’s shared fetch alive.
            stop(bookURL)
            progress[bookURL]?.stage = .waiting
            progress[bookURL]?.updatedAt = Date()
        }
        save()
        endBackgroundTask()
    }

    private func endBackgroundTaskIfIdle() {
        if tasks.isEmpty { endBackgroundTask() }
    }

    private func endBackgroundTask() {
        #if canImport(UIKit)
        guard backgroundTask != .invalid else { return }
        let identifier = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
        #endif
    }

    private func stop(_ bookURL: String) {
        runs[bookURL] = nil
        tasks.removeValue(forKey: bookURL)?.cancel()
    }

    private func save() {
        if restored { queue?.save(Array(progress.values)) }
        unsavedResults = 0
    }

    private static var finishedCutoff: Date { Date().addingTimeInterval(-7 * 24 * 60 * 60) }

    private func pruneFinished() {
        let cutoff = Self.finishedCutoff
        for record in Array(progress.values) where record.stage == .finished && record.updatedAt < cutoff {
            remove(record.bookURL)
        }
    }

    private func markSourceUnavailable(_ bookURL: String) {
        guard var record = progress[bookURL] else { return }
        record.stage = .finished
        record.updatedAt = Date()
        for job in record.jobs where !record.succeeded.contains(job.chapter.url) {
            record.failures[job.chapter.url] = "书源不可用"
        }
        progress[bookURL] = record
    }

    private func recoveringDownloads(for record: BookDownloadRecord) async -> BookDownloadRecord {
        guard let saved = try? await cache.cachedChapterURLs(bookURL: record.bookURL, sourceID: record.sourceID,
                                                             downloadedOnly: true) else { return record }
        let recovered = saved.intersection(record.jobs.map { $0.chapter.url })
        var updated = record
        updated.succeeded.formUnion(recovered)
        for url in recovered { updated.failures[url] = nil }
        return updated
    }

    func retryFailures(_ bookURL: String) {
        guard progress[bookURL]?.failures.isEmpty == false else { return }
        stop(bookURL)
        progress[bookURL]?.failures = [:]
        resume(bookURL)
    }

    func resume(_ bookURL: String) {
        guard tasks[bookURL] == nil, var record = progress[bookURL] else { return }
        let request = resolve.map { $0(record) } ?? requests[bookURL].map { (Optional($0.0), Optional($0.1)) }
        guard let (book, source) = request, let book else {
            remove(bookURL)
            return
        }
        guard let source, source.enabled else {
            markSourceUnavailable(bookURL)
            save()
            endBackgroundTaskIfIdle()
            return
        }
        if record.stage == .finished { record.failures = [:] }
        let id = UUID()
        runs[bookURL] = id
        record.stage = .downloading
        record.updatedAt = Date()
        progress[bookURL] = record
        save()
        let coordinator = coordinator, cache = cache
        tasks[bookURL] = Task { [weak self] in
            guard let self else { return }
            let recovered = await self.recoveringDownloads(for: record)
            guard !Task.isCancelled, self.runs[bookURL] == id else { return }
            if recovered != record {
                record = recovered
                self.progress[bookURL] = record
                self.save()
            }
            self.cachedURLs[bookURL, default: []].formUnion(record.succeeded)
            BookDownloadQueue.logger.info("Download starting with \(record.succeeded.count)/\(record.total) downloaded and \(record.failures.count) failed")
            let jobs = record.jobs.filter { !record.succeeded.contains($0.chapter.url) && record.failures[$0.chapter.url] == nil }
            await withTaskGroup(of: (String, String?).self) { group in
                var remaining = jobs.makeIterator()
                func enqueue() {
                    guard let job = remaining.next() else { return }
                    group.addTask {
                        guard !Task.isCancelled else { return (job.chapter.url, nil) }
                        var loaded = await coordinator.load(book: book, chapter: job.chapter,
                                                            source: source, nextChapterURL: job.nextChapterURL)
                        if loaded.loadedFromCache, BookSourceSwitchService.isPlaceholderChapter(loaded.report.content) {
                            loaded = await coordinator.load(book: book, chapter: job.chapter, source: source,
                                                            nextChapterURL: job.nextChapterURL, forceRefresh: true)
                        }
                        BookDownloadQueue.logger.info("Chapter \(job.chapter.index) loadedFromCache=\(loaded.loadedFromCache)")
                        guard !Task.isCancelled else { return (job.chapter.url, nil) }
                        let report = loaded.report
                        if let error = report.diagnostics.first(where: { $0.severity == .error }) {
                            return (job.chapter.url, error.message)
                        }
                        guard !report.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return (job.chapter.url, "正文为空")
                        }
                        if BookSourceSwitchService.isPlaceholderChapter(report.content) {
                            return (job.chapter.url, "书源返回正文占位提示")
                        }
                        do {
                            try await cache.save(.init(bookURL: bookURL, chapterURL: job.chapter.url, title: report.title,
                                                       content: report.content, supplementalContent: report.supplementalContent,
                                                       sourceID: source.id), downloaded: true)
                            return (job.chapter.url, nil)
                        } catch { return (job.chapter.url, error.localizedDescription) }
                    }
                }
                for _ in 0..<min(3, jobs.count) { enqueue() }
                while let (url, error) = await group.next() {
                    guard !Task.isCancelled, self.runs[bookURL] == id else { break }
                    if let error { record.failures[url] = error }
                    else {
                        record.succeeded.insert(url)
                        self.cachedURLs[bookURL, default: []].insert(url)
                    }
                    record.updatedAt = Date()
                    self.progress[bookURL] = record
                    self.unsavedResults += 1
                    if self.unsavedResults >= 5 { self.save() }
                    enqueue()
                }
            }
            guard !Task.isCancelled, self.runs[bookURL] == id else { return }
            record.stage = .finished
            record.updatedAt = Date()
            self.progress[bookURL] = record
            if !record.failures.isEmpty {
                DiagnosticLog.shared.record(.warning, category: "下载", message: "《\(book.publicDisplayName)》有 \(record.failures.count) 章下载失败")
            }
            self.tasks[bookURL] = nil
            self.runs[bookURL] = nil
            self.save()
            self.endBackgroundTaskIfIdle()
        }
    }
}
