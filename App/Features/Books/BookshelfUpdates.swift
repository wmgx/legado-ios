import Combine
import Foundation
import Network
#if SWIFT_PACKAGE
import LegadoCore
#endif

extension BookLibraryModel {
    func publishBooks(_ updated: [Book], redraw: Bool = true) {
        if redraw { objectWillChange.send() }
        bookChanges.send(updated)
        DiagnosticLog.shared.setPrivateBookNames(updated.filter(\.isPrivate).map(\.name))
    }

    // Within the latest book's current chapter only the character offset and clock
    // change. Persist both and notify sync, without redrawing the shelf.
    func progressChangesShelf(from previous: Book, to current: Book) -> Bool {
        var comparable = previous
        comparable.durChapterPos = current.durChapterPos
        comparable.durChapterTime = current.durChapterTime
        return previous.durChapterTime == 0 || comparable != current || books.contains {
            $0.id != current.id && $0.durChapterTime >= previous.durChapterTime
        }
    }

    func checkOnForeground(sources: [BookSource]) async {
        let elapsed = Date().timeIntervalSince1970 - progressDefaults.double(forKey: "lastShelfUpdateCheck")
        guard elapsed >= 1800 else {
            DiagnosticLog.shared.record(.info, category: "书架更新", message: "回到前台：距上次检查不足 30 分钟")
            return
        }
        DiagnosticLog.shared.record(.info, category: "书架更新", message: "回到前台：开始检查更新")
        await checkForUpdates(sources: sources, onlyRead: progressDefaults.bool(forKey: "onlyUpdateRead"), reportsResult: false)
    }

    func downloadNewChapters(sources: [String: BookSource], defaults: UserDefaults, coordinator: BookUpdateCoordinator) async {
        let cutoff = Int64(Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970 * 1000)
        func eligible(_ book: Book) -> Bool {
            book.origin != "local" && book.durChapterTime >= cutoff && book.lastCheckCount > 0
        }
        guard defaults.bool(forKey: "autoDownloadNewChapters"), books.contains(where: { eligible($0) }) else { return }
        let monitor = NWPathMonitor()
        let path = await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path)
            }
            monitor.start(queue: DispatchQueue(label: "bookshelf.download.path"))
        }
        let wifiOnly = defaults.object(forKey: "autoDownloadWiFiOnly") as? Bool ?? true
        guard path.status == .satisfied, !wifiOnly || (!path.isExpensive && !path.isConstrained) else { return }
        let downloads = BookDownloadModel.shared
        for book in books where eligible(book) {
            guard let source = sources[book.origin], source.enabled else { continue }
            let chapters = await coordinator.storedChapters(bookURL: book.bookUrl)
            do {
                let saved = try await downloads.cache.cachedChapterURLs(bookURL: book.bookUrl, sourceID: source.id, downloadedOnly: true)
                guard let current = books.first(where: { $0.id == book.id && $0.origin == source.id }),
                      eligible(current), defaults.bool(forKey: "autoDownloadNewChapters"),
                      downloads.progress[current.id].map({ $0.stage == .finished }) ?? true else { continue }
                let jobs = Self.newChapterJobs(chapters, count: current.lastCheckCount, saved: saved)
                downloads.start(book: current, source: source, jobs: jobs)
            } catch {
                DiagnosticLog.shared.record(.warning, category: "下载", message: "《\(book.publicDisplayName)》读取离线目录失败")
            }
        }
    }

    static func newChapterJobs(_ chapters: [BookChapter], count: Int, saved: Set<String>) -> [ChapterCacheJob] {
        let tail = Array(chapters.lazy.filter { !$0.isVolume }.suffix(max(0, count)))
        return ChapterCachePlanner.plan(chapters: tail, startIndex: 0).filter { !saved.contains($0.chapter.url) }
    }

    static func sortedShelf(_ books: [Book], by mode: String) -> [Book] {
        books.sorted {
            if mode == "update" {
                let left = $0.origin == "local" ? 0 : $0.latestChapterTime
                let right = $1.origin == "local" ? 0 : $1.latestChapterTime
                if left != right { return left > right }
            }
            return $0.durChapterTime > $1.durChapterTime
        }
    }
}
