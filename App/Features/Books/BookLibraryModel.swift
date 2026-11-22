import Foundation
import OSLog
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if SWIFT_PACKAGE
import LegadoCore
#endif

final class LocalBookImportFile: Identifiable, @unchecked Sendable {
    let url: URL
    private let hasSecurityScope: Bool

    init(url: URL) {
        self.url = url
        hasSecurityScope = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if hasSecurityScope { url.stopAccessingSecurityScopedResource() }
    }
}

@MainActor
final class AppBackgroundTask {
    #if canImport(UIKit)
    private var id = UIBackgroundTaskIdentifier.invalid
    #endif

    init(name: String) {
        #if canImport(UIKit)
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        #endif
    }

    func end() {
        #if canImport(UIKit)
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
        #endif
    }
}

enum AppBookChapterRepository {
    static func live() -> any BookChapterRepository {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Legado", isDirectory: true)
        guard let database = try? LegadoDatabase(url: base.appendingPathComponent("legado.sqlite3")) else {
            return FileBookChapterRepository.live()
        }
        return SQLiteBookChapterRepository(
            database: database,
            legacyDirectory: base.appendingPathComponent("Chapters", isDirectory: true)
        )
    }
}

@MainActor
final class BookLibraryModel: ObservableObject {
    @Published private(set) var books: [Book] = [] {
        didSet { DiagnosticLog.shared.setPrivateBookNames(books.filter(\.isPrivate).map(\.name)) }
    }
    @Published private(set) var groups: [BookGroup] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var updateMessage: String?
    private(set) var updateHadFailures = false
    @Published private(set) var isCheckingUpdates = false

    private let repository: any BookRepository
    private let localDirectory: URL
    let localFiles: LocalFileService
    private let localService = LocalBookService.live()
    private let updateCoordinator: BookUpdateCoordinator
    private let chapterRepository: any BookChapterRepository
    private let groupRepository: any BookGroupRepository
    private let pendingProgressKey = "pendingBookReadingProgress"
    private let progressDefaults: UserDefaults
    private var pendingProgress: [String: BookProgress]
    private var bookSaveTask: Task<Bool, Never>?
    private var bookSaveGeneration = 0
    private var persistedBooks: [Book] = []
    private var groupSaveTask: Task<Bool, Never>?
    private var groupSaveGeneration = 0
    private var persistedGroups: [BookGroup] = []
    private var deletingGroupIDs: Set<Int64> = []
    private var checkedLocalImports = false

    init(
        repository: any BookRepository,
        localDirectory: URL? = nil,
        updateCoordinator: BookUpdateCoordinator = .init(),
        chapterRepository: any BookChapterRepository = FileBookChapterRepository.live(),
        groupRepository: any BookGroupRepository = InMemoryBookGroupRepository(),
        progressDefaults: UserDefaults = .standard
    ) {
        self.repository = repository
        self.localDirectory = localDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("LegadoLocalBooks")
        localFiles = LocalFileService(directory: self.localDirectory)
        self.updateCoordinator = updateCoordinator
        self.chapterRepository = chapterRepository
        self.groupRepository = groupRepository
        self.progressDefaults = progressDefaults
        pendingProgress = (progressDefaults.data(forKey: pendingProgressKey)
            .flatMap { try? JSONDecoder().decode([String: BookProgress].self, from: $0) }) ?? [:]
    }

    static func live() -> BookLibraryModel {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Legado", isDirectory: true)
        let legacyBooks = base.appendingPathComponent("books.json")
        guard let database = try? LegadoDatabase(url: base.appendingPathComponent("legado.sqlite3")) else {
            return BookLibraryModel(
                repository: FileBookRepository(fileURL: legacyBooks),
                localDirectory: base.appendingPathComponent("LocalBooks", isDirectory: true),
                groupRepository: FileBookGroupRepository(fileURL: base.appendingPathComponent("book-groups.json"))
            )
        }
        let chapters = SQLiteBookChapterRepository(
            database: database,
            legacyDirectory: base.appendingPathComponent("Chapters", isDirectory: true)
        )
        return BookLibraryModel(
            repository: SQLiteBookRepository(database: database, legacyFileURL: legacyBooks),
            localDirectory: base.appendingPathComponent("LocalBooks", isDirectory: true),
            updateCoordinator: BookUpdateCoordinator(repository: chapters),
            chapterRepository: chapters,
            groupRepository: SQLiteBookGroupRepository(
                database: database,
                legacyFileURL: base.appendingPathComponent("book-groups.json")
            )
        )
    }

    static func demo(books: [Book]) -> BookLibraryModel {
        BookLibraryModel(repository: InMemoryBookRepository(books: books))
    }

    func load() async {
        do {
            async let storedBooks = repository.load()
            async let storedGroups = groupRepository.load()
            let loaded = try await storedBooks
            if !checkedLocalImports {
                checkedLocalImports = true
                do {
                    try await localFiles.recoverImports(referencedBy: Set(loaded.map(\.bookUrl)))
                } catch {
                    checkedLocalImports = false
                    Logger(subsystem: "com.epiboly.legado", category: "local-import")
                        .error("Could not recover interrupted local book imports")
                }
            }
            books = loaded
            persistedBooks = books
            await normalizeStoredAuthors()
            groups = try await storedGroups
            persistedGroups = groups
            if groups.isEmpty {
                await persistGroups([.init(groupId: BookGroup.idAll, groupName: "全部", order: 0)])
            }
            for book in books where book.origin == "local" && book.coverUrl?.isEmpty != false {
                guard !Task.isCancelled, let url = URL(string: book.bookUrl),
                      url.isFileURL, url.pathExtension.lowercased() == "epub" else { continue }
                if let cover = try? await Task.detached(priority: .utility, operation: { [localService] in
                    try localService.loadCover(at: url)
                }).value {
                    await restoreLocalCover(for: book, dataURL: "data:image/png;base64,\(cover.base64EncodedString())")
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func contains(_ book: Book) -> Bool {
        books.contains { $0.bookUrl == book.bookUrl }
    }

    /// 书架上同一本书（书名 + 规范化作者相同）只保留一条。
    private static func isSameBook(_ lhs: Book, _ rhs: Book) -> Bool {
        isSameBook(lhs, name: rhs.name, normalizedAuthor: MetadataTextSanitizer.author(rhs.author))
    }

    private static func isSameBook(_ book: Book, name: String, normalizedAuthor: String) -> Bool {
        book.name == name && MetadataTextSanitizer.author(book.author) == normalizedAuthor
    }

    func matchingSearchBook(_ result: SearchBook) -> Book? {
        let author = MetadataTextSanitizer.author(result.author)
        guard !author.isEmpty else { return nil }
        return books.first { Self.isSameBook($0, name: result.name, normalizedAuthor: author) }
    }

    /// 旧版本存下的作者可能带「作者：」等前缀；规范化后若会与其他条目重复则保留原样，不自动删书。
    private func normalizeStoredAuthors() async {
        var updated = books
        for index in updated.indices {
            let author = MetadataTextSanitizer.author(updated[index].author)
            guard author != updated[index].author else { continue }
            let clashes = updated.indices.contains {
                $0 != index && updated[$0].name == updated[index].name && updated[$0].author == author
            }
            if !clashes { updated[index].author = author }
        }
        if updated != books { await persist(updated) }
    }

    func addOrUpdate(_ book: Book) async {
        var book = book
        if let existing = books.first(where: { $0.bookUrl == book.bookUrl }) {
            book.isPrivate = existing.isPrivate
            if book.lastCheckTime <= existing.lastCheckTime {
                book.lastCheckCount = existing.lastCheckCount
                if book.lastCheckTime < existing.lastCheckTime {
                    book.lastCheckTime = existing.lastCheckTime
                    book.totalChapterNum = existing.totalChapterNum
                    book.latestChapterTitle = existing.latestChapterTitle
                    book.latestChapterTime = existing.latestChapterTime
                }
            } else {
                book.lastCheckCount = existing.lastCheckCount + max(0, book.totalChapterNum - existing.totalChapterNum)
            }
        }
        if let existing = books.first(where: { $0.bookUrl == book.bookUrl }),
           let read = existing.readConfig?.readChapterTitles, !read.isEmpty {
            if book.readConfig == nil { book.readConfig = BookReadConfig() }
            let merged = Set(read + (book.readConfig?.readChapterTitles ?? [])).sorted()
            book.readConfig?.readChapterTitles = merged
        }
        if let existing = books.first(where: { $0.bookUrl == book.bookUrl }),
           existing.durChapterTime > book.durChapterTime {
            applyProgress(BookProgress(book: existing), to: &book)
        }
        let pending = pendingProgress[book.bookUrl]
        if let pending {
            if pending.durChapterTime > book.durChapterTime {
                applyProgress(pending, to: &book)
            }
        }
        // 从另一个书源加入书架上已有的同一本书，按换源处理，替换原条目。
        if !books.contains(where: { $0.bookUrl == book.bookUrl }),
           let existing = books.first(where: { Self.isSameBook($0, book) }) {
            await replace(oldBookURL: existing.bookUrl, with: book)
            if pending != nil, books.contains(where: { $0.bookUrl == book.bookUrl }) {
                pendingProgress[book.bookUrl] = nil
                persistPendingProgress()
            }
            return
        }
        var updated = books
        if let index = updated.firstIndex(where: { $0.bookUrl == book.bookUrl }) {
            updated[index] = book
        } else {
            updated.append(book)
        }
        if await persist(updated), let pending, pendingProgress[book.bookUrl] == pending {
            pendingProgress[book.bookUrl] = nil
            persistPendingProgress()
        }
    }

    @discardableResult
    func replace(oldBookURL: String, with book: Book, preservesSourceData: Bool = false, chapters: [BookChapter]? = nil) async -> Bool {
        guard let oldBook = books.first(where: { $0.bookUrl == oldBookURL }) else {
            if let chapters {
                if let existing = books.first(where: { Self.isSameBook($0, book) }) {
                    return await replace(oldBookURL: existing.bookUrl, with: book, preservesSourceData: preservesSourceData, chapters: chapters)
                }
                return await persist(books + [book], directory: (book.bookUrl, chapters))
            }
            await addOrUpdate(book)
            return contains(book) && errorMessage == nil
        }
        var book = book
        // 书架按书名 + 作者唯一（数据库有唯一索引）：换到的新源若与书架上另一条同名同作者，一并替换，否则写盘失败会回滚到旧源。
        let duplicates = books.filter {
            $0.bookUrl != oldBookURL && ($0.bookUrl == book.bookUrl || Self.isSameBook($0, book))
        }
        book.isPrivate = oldBook.isPrivate || duplicates.contains(where: \.isPrivate)
        let read = ([oldBook] + duplicates).flatMap { $0.readConfig?.readChapterTitles ?? [] }
        if !read.isEmpty {
            if book.readConfig == nil { book.readConfig = BookReadConfig() }
            let merged = Set(read + (book.readConfig?.readChapterTitles ?? [])).sorted()
            book.readConfig?.readChapterTitles = merged
        }
        let duplicateURLs = Set(duplicates.map(\.bookUrl))
        var updated = books.filter { !duplicateURLs.contains($0.bookUrl) }
        guard let index = updated.firstIndex(where: { $0.bookUrl == oldBookURL }) else { return false }
        updated[index] = book
        let removed = duplicateURLs.union([oldBookURL]).subtracting([book.bookUrl])
        guard await persist(updated, directory: chapters.map { (book.bookUrl, $0) }) else { return false }
        if !removed.isEmpty { await cleanupRemovedBooks(removed, preservesSourceData: preservesSourceData) }
        return true
    }

    func updateProgress(for book: Book, chapter: BookChapter, position: Int = 0, epubLocation: String? = nil, markRead: Bool = true) async {
        guard let index = books.firstIndex(where: { $0.bookUrl == book.bookUrl }) else {
            var reading = book
            if epubLocation != nil, reading.readConfig == nil { reading.readConfig = BookReadConfig() }
            reading.readConfig?.epubLocation = epubLocation
            reading.durChapterIndex = chapter.index
            reading.durChapterTitle = chapter.title
            reading.durChapterPos = max(position, 0)
            reading.durChapterTime = Int64(Date().timeIntervalSince1970 * 1_000)
            pendingProgress[book.bookUrl] = BookProgress(book: reading)
            persistPendingProgress()
            return
        }
        var updated = books
        if updated[index].readConfig == nil { updated[index].readConfig = BookReadConfig() }
        var read = updated[index].readConfig?.readChapterTitles ?? []
        if markRead, !chapter.isVolume, !read.contains(chapter.title) { read.append(chapter.title) }
        updated[index].readConfig?.readChapterTitles = read
        updated[index].readConfig?.epubLocation = epubLocation
        updated[index].durChapterIndex = chapter.index
        updated[index].durChapterTitle = chapter.title
        updated[index].durChapterPos = max(position, 0)
        updated[index].durChapterTime = Int64(Date().timeIntervalSince1970 * 1_000)
        updated[index].lastCheckCount = 0
        updated[index].totalChapterNum = max(updated[index].totalChapterNum, chapter.index + 1)
        await persist(updated)
    }

    private func applyProgress(_ progress: BookProgress, to book: inout Book) {
        if progress.epubLocation != nil, book.readConfig == nil { book.readConfig = BookReadConfig() }
        book.readConfig?.epubLocation = progress.epubLocation
        book.durChapterIndex = progress.durChapterIndex
        book.durChapterTitle = progress.durChapterTitle
        book.durChapterPos = progress.durChapterPos
        book.durChapterTime = progress.durChapterTime
    }

    func applySyncedReadingState(progress: [String: BookProgress], configurations: [String: (expected: BookReadConfig?, value: BookReadConfig)]) async {
        var resolved = progress
        for (url, var position) in progress {
            let chapters = (try? await chapterRepository.load(bookURL: url)) ?? []
            if let title = position.durChapterTitle, let chapter = chapters.first(where: { $0.title == title && !$0.isVolume }) {
                position.durChapterIndex = chapter.index
                resolved[url] = position
            } else if !chapters.isEmpty, !chapters.contains(where: { $0.index == position.durChapterIndex && !$0.isVolume }) {
                resolved[url] = nil
            }
        }
        var updated = books
        for index in updated.indices {
            let url = updated[index].bookUrl
            if let change = configurations[url], updated[index].readConfig == change.expected {
                var config = change.value
                config.epubLocation = updated[index].readConfig?.epubLocation
                config.readChapterTitles = Set((config.readChapterTitles ?? []) + (updated[index].readConfig?.readChapterTitles ?? [])).sorted()
                updated[index].readConfig = config
            }
            if let position = resolved[url], position.durChapterTime > updated[index].durChapterTime {
                applyProgress(position, to: &updated[index])
            }
        }
        if updated != books { await persist(updated) }
    }

    func importSyncedBook(from url: URL, metadata: Book, replacing oldURL: String? = nil) async throws {
        let stored = try await localFiles.importFile(from: url)
        do {
            let report = try await Task.detached { [localService] in try localService.openFile(at: stored) }.value
            var book = metadata
            book.bookUrl = stored.absoluteString
            book.tocUrl = report.book.tocUrl
            book.originName = stored.lastPathComponent
            book.coverUrl = report.book.coverUrl
            guard await persist(books.filter { $0.bookUrl != oldURL } + [book]) else { throw LocalFileError.saveFailed(errorMessage ?? "无法保存同步书籍") }
        } catch {
            if let staged = try? await localFiles.stageRemoval(stored) { try? await localFiles.finishRemoval(staged) }
            throw error
        }
    }

    func restoreLocalCover(for book: Book, dataURL: String) async {
        guard let index = books.firstIndex(where: { $0.bookUrl == book.bookUrl }),
              books[index].origin == "local", books[index].coverUrl?.isEmpty != false else { return }
        var updated = books
        updated[index].coverUrl = dataURL
        await persist(updated)
    }

    private func persistPendingProgress() {
        if pendingProgress.isEmpty {
            progressDefaults.removeObject(forKey: pendingProgressKey)
        } else if let data = try? JSONEncoder().encode(pendingProgress) {
            progressDefaults.set(data, forKey: pendingProgressKey)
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

    func checkForUpdates(sources: [BookSource], onlyRead: Bool = false, reportsResult: Bool = true) async {
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true
        updateMessage = nil
        defer { isCheckingUpdates = false }

        let sourceByURL = Dictionary(sources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { _, latest in latest })
        let requestedBooks = books.filter { $0.canUpdate && $0.origin != "local" && (!onlyRead || $0.durChapterTime > 0) }
        var checked = 0
        var added = 0
        var failed = 0
        for requestedBook in requestedBooks {
            guard let source = sourceByURL[requestedBook.origin], source.enabled else {
                failed += 1
                DiagnosticLog.shared.record(.warning, category: "书架更新", message: "《\(requestedBook.publicDisplayName)》书源不可用或已停用")
                continue
            }
            let report = await updateCoordinator.refresh(book: requestedBook, source: source)
            checked += 1
            if report.refreshed, !report.diagnostics.contains(where: { $0.severity == .error }) {
                // Network requests suspend this actor. Merge the new directory
                // into the current shelf, including any progress or edits made
                // while the request was running, and never resurrect removals.
                guard let index = books.firstIndex(where: {
                    $0.bookUrl == requestedBook.bookUrl && $0.origin == requestedBook.origin
                }) else { continue }
                var updated = books
                var current = updated[index]
                // The cached directory may already be newer than the shelf metadata.
                current.totalChapterNum = max(current.totalChapterNum, report.chapters.count - report.addedChapterCount)
                let merged = BookUpdateMerger().merge(
                    book: current,
                    oldChapters: [],
                    newChapters: report.chapters,
                    now: report.book.lastCheckTime
                )
                updated[index] = merged.book
                if await persist(updated, publishesError: false) {
                    added += merged.addedChapterCount
                } else {
                    failed += 1
                }
            } else {
                failed += 1
                let reason = report.diagnostics.first { $0.severity == .error }?.message ?? "目录为空"
                DiagnosticLog.shared.record(.warning, category: "书架更新", message: "《\(requestedBook.publicDisplayName)》更新失败：\(reason)")
            }
        }

        progressDefaults.set(Date().timeIntervalSince1970, forKey: "lastShelfUpdateCheck")
        DiagnosticLog.shared.record(failed > 0 ? .warning : .info, category: "书架更新", message: "检查结束，新增 \(added) 章，失败 \(failed) 本")
        guard reportsResult else { return }
        updateHadFailures = failed > 0
        if checked == 0 && failed == 0 {
            updateMessage = "暂无可更新的书"
        } else if failed > 0 {
            updateMessage = "\(failed) 本更新失败"
        } else {
            updateMessage = added > 0 ? "新增 \(added) 章" : "\(checked) 本目录已是最新"
        }
    }

    func remove(at offsets: IndexSet) async {
        var updated = books
        updated.remove(atOffsets: offsets)
        let removed = Set(books.map(\.bookUrl)).subtracting(updated.map(\.bookUrl))
        if await persist(updated) { await cleanupRemovedBooks(Set(removed)) }
    }

    var visibleGroups: [BookGroup] {
        groups.filter(\.show).sorted {
            $0.order == $1.order ? $0.groupId < $1.groupId : $0.order < $1.order
        }
    }

    var publicBooks: [Book] { books.filter { !$0.isPrivate } }

    func privateBooks(unlocked: Bool) -> [Book] {
        unlocked ? books.filter(\.isPrivate) : []
    }

    func isPrivateBook(_ book: Book) -> Bool {
        if let stored = books.first(where: { $0.id == book.id || Self.isSameBook($0, book) }) {
            return stored.isPrivate
        }
        return book.isPrivate
    }

    func isPrivateBook(named name: String) -> Bool {
        books.contains { $0.isPrivate && $0.name == name }
    }

    @discardableResult
    func setPrivate(_ book: Book, _ isPrivate: Bool) async -> Bool {
        guard contains(book) else { return false }
        return await setPrivate([book.id], isPrivate)
    }

    func books(in group: BookGroup) -> [Book] {
        let books = publicBooks
        switch group.groupId {
        case BookGroup.idAll: return books
        case BookGroup.idLocal: return books.filter { $0.origin == "local" }
        case BookGroup.idNetNone: return books.filter { $0.origin != "local" && $0.group == 0 }
        case BookGroup.idLocalNone: return books.filter { $0.origin == "local" && $0.group == 0 }
        default:
            return group.groupId > 0
                ? books.filter { ($0.group & group.groupId) != 0 }
                : books
        }
    }

    func createGroup(name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.contains(where: { $0.groupName == name }) else { return }
        let used = groups.filter { $0.groupId > 0 }.reduce(Int64(0)) { $0 | $1.groupId }
            | books.reduce(Int64(0)) { $0 | $1.group }
            | deletingGroupIDs.reduce(Int64(0), |)
        guard let nextID = (0..<63).map({ Int64(1) << $0 }).first(where: { used & $0 == 0 }) else {
            errorMessage = "自定义分组已达到上限（63 个），请先删除不再使用的分组。"
            return
        }
        await persistGroups(groups + [.init(groupId: nextID, groupName: name, order: groups.count)])
    }

    func renameGroup(_ group: BookGroup, name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        var updated = groups
        updated[index].groupName = name
        await persistGroups(updated)
    }

    func setGroupVisible(_ group: BookGroup, visible: Bool) async {
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        var updated = groups
        updated[index].show = visible
        await persistGroups(updated)
    }

    func moveGroups(from offsets: IndexSet, to destination: Int) async {
        var editable = groups.filter { $0.groupId > 0 }.sorted { $0.order < $1.order }
        editable.move(fromOffsets: offsets, toOffset: destination)
        var updated = groups
        for (order, group) in editable.enumerated() {
            if let index = updated.firstIndex(where: { $0.id == group.id }) {
                updated[index].order = order + 1
            }
        }
        await persistGroups(updated)
    }

    func deleteGroup(_ group: BookGroup) async {
        guard group.groupId > 0, !deletingGroupIDs.contains(group.id),
              let stored = groups.first(where: { $0.id == group.id }) else { return }
        deletingGroupIDs.insert(group.id)
        defer { deletingGroupIDs.remove(group.id) }
        if let sqlite = groupRepository as? SQLiteBookGroupRepository {
            _ = await bookSaveTask?.value
            _ = await groupSaveTask?.value
            do {
                try await sqlite.deleteGroupAndMemberships(group.id)
                await load()
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        guard await persistGroups(groups.filter { $0.id != group.id }) else { return }
        var updated = books
        for index in updated.indices { updated[index].group &= ~group.groupId }
        if !(await persist(updated)) {
            let saveError = errorMessage
            await persistGroups(groups + [stored])
            errorMessage = saveError
        }
    }

    func setBook(_ book: Book, in group: BookGroup, included: Bool) async {
        guard group.groupId > 0, let index = books.firstIndex(where: { $0.id == book.id }) else { return }
        var updated = books
        if included { updated[index].group |= group.groupId }
        else { updated[index].group &= ~group.groupId }
        await persist(updated)
    }

    func remove(bookURL: String) async {
        _ = await remove(bookURLs: [bookURL])
    }

    func remove(bookURLs: Set<String>) async -> Bool {
        guard await persist(books.filter { !bookURLs.contains($0.bookUrl) }) else { return false }
        await cleanupRemovedBooks(bookURLs)
        return true
    }

    private func cleanupRemovedBooks(_ urls: Set<String>, preservesSourceData: Bool = false) async {
        for url in urls where !books.contains(where: { $0.bookUrl == url }) {
            pendingProgress[url] = nil
            if !preservesSourceData {
                BookDownloadModel.shared.remove(url)
                try? await chapterRepository.remove(bookURL: url)
            }
        }
        persistPendingProgress()
    }

    func importLocalFiles(_ urls: [URL]) async {
        await importPickedLocalFiles(urls.map { LocalBookImportFile(url: $0) })
    }

    func importPickedLocalFiles(_ files: [LocalBookImportFile]) async {
        // Keep the picker grants alive through the review and asynchronous copy.
        let background = AppBackgroundTask(name: "legado-import")
        defer {
            background.end()
            withExtendedLifetime(files) {}
        }
        var failures: [String] = []
        for file in files {
            let url = file.url
            do {
                let file = try await localFiles.stageImport(from: url)
                do {
                    let book = try await Task.detached { [localService] in
                        try localService.openFile(at: file.staged).book
                    }.value
                    _ = try await saveLocalBook(book, staged: file)
                } catch {
                    try? await localFiles.finishImport(file, keepingBook: false)
                    throw error
                }
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    func addLocalFile(at url: URL) async throws {
        guard !books.contains(where: { $0.bookUrl == url.absoluteString }) else { return }
        let report = try await Task.detached { [localService] in try localService.openFile(at: url) }.value
        guard !books.contains(where: { $0.bookUrl == url.absoluteString }) else { return }
        guard await persist(books + [report.book]) else {
            throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
        }
    }

    func saveLocalBook(_ proposed: Book, staged: StagedLocalFile?) async throws -> Book {
        var book = proposed
        if let staged {
            book.bookUrl = staged.original.absoluteString
            try await localFiles.publishImport(staged)
            #if DEBUG
            await Task.detached { LegadoDatabase.interruptionCheckpoint("local-import") }.value
            #endif
            if !(await persist(books + [book])) {
                // A queued shelf edit may have included the book after this save started.
                _ = await bookSaveTask?.value
                if !persistedBooks.contains(where: { $0.bookUrl == book.bookUrl }) {
                    try await localFiles.withdrawImport(staged)
                    throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
                }
            }
            try? await localFiles.finishImport(staged, keepingBook: true)
        } else {
            guard let index = books.firstIndex(where: { $0.bookUrl == book.bookUrl }) else {
                throw LocalFileError.missingFile
            }
            var updated = books
            updated[index] = book
            guard await persist(updated) else {
                throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
            }
        }
        return book
    }

    func renameLocalFile(at url: URL, to name: String) async throws {
        let target = try await localFiles.rename(url, to: name)
        guard target != url else { return }
        var updated = books
        for index in updated.indices where updated[index].origin == "local" && updated[index].bookUrl == url.absoluteString {
            updated[index].bookUrl = target.absoluteString
            updated[index].originName = target.lastPathComponent
        }
        guard await persist(updated) else {
            _ = try await localFiles.rename(target, to: url.lastPathComponent)
            throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
        }
        if let progress = pendingProgress.removeValue(forKey: url.absoluteString) {
            pendingProgress[target.absoluteString] = progress
            persistPendingProgress()
        }
        try? await chapterRepository.remove(bookURL: url.absoluteString)
    }

    func deleteLocalFile(at url: URL) async throws {
        let staged: StagedLocalFile?
        if url.isFileURL,
           books.contains(where: { $0.origin == "local" && $0.bookUrl == url.absoluteString }),
           !FileManager.default.fileExists(atPath: url.path) {
            // Stale shelf paths can belong to a previous app container. Only
            // remove their metadata; existing files still require containment.
            staged = nil
        } else {
            staged = try await localFiles.stageRemoval(url)
        }
        guard await persist(books.filter { $0.bookUrl != url.absoluteString }) else {
            if let staged { try await localFiles.restore(staged) }
            throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
        }
        pendingProgress[url.absoluteString] = nil
        persistPendingProgress()
        try? await chapterRepository.remove(bookURL: url.absoluteString)
        if let staged { try await localFiles.finishRemoval(staged) }
    }

    func clearError() { errorMessage = nil }

    func reloadAfterShelfRestore(resetPendingProgress: Bool) async {
        if resetPendingProgress { pendingProgress = [:] }
        await load()
    }

    func clearUpdateMessage() { updateMessage = nil }

    func reportError(_ error: Error) { errorMessage = error.localizedDescription }

    @discardableResult
    func persist(_ updated: [Book], directory: (bookURL: String, chapters: [BookChapter])? = nil, publishesError: Bool = true) async -> Bool {
        // Publish before suspending so the next mutation sees the latest
        // shelf. Serialize disk writes to keep their order identical to it.
        books = updated
        bookSaveGeneration &+= 1
        let generation = bookSaveGeneration
        let previousSave = bookSaveTask
        let save = Task { @MainActor [weak self, repository, chapterRepository] in
            _ = await previousSave?.value
            do {
                if let directory, let sqlite = repository as? SQLiteBookRepository {
                    try await sqlite.save(updated, chapters: directory.chapters, bookURL: directory.bookURL)
                } else {
                    if let directory {
                        try await chapterRepository.save(directory.chapters, bookURL: directory.bookURL)
                    }
                    try await repository.save(updated)
                }
                self?.persistedBooks = updated
                if self?.bookSaveGeneration == generation { self?.errorMessage = nil }
                return true
            } catch {
                if let self, bookSaveGeneration == generation {
                    books = persistedBooks
                    if publishesError { errorMessage = error.localizedDescription }
                    else { DiagnosticLog.shared.record(.warning, category: "书架更新", message: error.localizedDescription) }
                }
                return false
            }
        }
        bookSaveTask = save
        let succeeded = await save.value
        if bookSaveGeneration == generation { bookSaveTask = nil }
        return succeeded
    }

    @discardableResult
    private func persistGroups(_ updated: [BookGroup]) async -> Bool {
        groups = updated
        groupSaveGeneration &+= 1
        let generation = groupSaveGeneration
        let previousSave = groupSaveTask
        let save = Task { @MainActor [weak self, groupRepository] in
            _ = await previousSave?.value
            do {
                try await groupRepository.save(updated)
                self?.persistedGroups = updated
                if self?.groupSaveGeneration == generation { self?.errorMessage = nil }
                return true
            } catch {
                if let self, groupSaveGeneration == generation {
                    groups = persistedGroups
                    errorMessage = error.localizedDescription
                }
                return false
            }
        }
        groupSaveTask = save
        let succeeded = await save.value
        if groupSaveGeneration == generation { groupSaveTask = nil }
        return succeeded
    }
}

