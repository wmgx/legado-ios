import Foundation
import CoreFoundation
import Darwin
import OSLog
import WebKit

@MainActor
struct BackupData {
    struct Result: Identifiable {
        let id: BackupCategory
        var skipped: [String] = []
        var added = 0
        var updated = 0
        var unchanged = 0
        var error: String?
    }

    let library: BookLibraryModel
    let sources: SourceLibraryModel
    let rules: ReplaceRuleLibraryModel
    let activity: ReadingActivityModel
    let rss: RSSLibraryModel
    let subscriptions: RuleSubscriptionModel

    private let defaults = UserDefaults.standard
    private static let preferenceKeys = ICloudSyncModel.preferenceKeys.union([
        "bookshelfLastGridLayout", "lastCustomSpeechTimerMinutes", "readerBrightness", "speechTimerFinishChapter"
    ])
    private let runtime = BookSourceRuntimeStore.shared
    private static var restoring = false
    private static let downloads = LegadoDatabase.defaultURL().deletingLastPathComponent()
        .appendingPathComponent("Downloads", isDirectory: true)

    func snapshot() async throws -> ReadingBackup {
        let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
        var backup = ReadingBackup()
        try backup.set(library.books, at: "bookshelf.json")
        try backup.set(library.groups, at: "bookGroup.json")
        try backup.set(activity.bookmarks, at: "bookmark.json")
        try backup.set(activity.readRecords.map {
            AndroidReadRecord(deviceId: $0.deviceId, bookName: $0.bookName, readTime: $0.readTime, lastRead: $0.lastRead)
        }, at: "readRecord.json")
        try backup.set(activity.readRecords, at: "legado-ios/readRecord.json")
        try backup.set(sources.sources, at: "bookSource.json")
        try backup.set(rules.rules.map {
            var rule = $0
            rule.sortOrder = Int(Int32(clamping: rule.sortOrder))
            return rule
        }, at: "replaceRule.json")
        try backup.set(await database.loadTxtTocRules(), at: "txtTocRule.json")
        try backup.set(rss.sources, at: "rssSources.json")
        let stars = try await database.loadRssStars()
        if !stars.isEmpty { try backup.set(stars, at: "rssStar.json") }
        try backup.set(subscriptions.values, at: "sourceSub.json")
        try backup.set(await database.loadHttpTTS(), at: "httpTTS.json")
        var settings: [String: Data] = [:]
        for key in Self.preferenceKeys {
            if let value = defaults.object(forKey: key) {
                settings[key] = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
            }
        }
        try backup.set(settings, at: "legado-ios/settings.json")
        return backup
    }

    func files() async throws -> [String: URL] {
        let local = try await library.localFiles.list()
        let downloads = Self.downloads
        return try await Task.detached(priority: .utility) {
            var files = Dictionary(uniqueKeysWithValues: local.map {
                (BackupCategory.local.filePrefix + $0.url.lastPathComponent, $0.url)
            })
            if FileManager.default.fileExists(atPath: downloads.path) {
                for url in try FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if values.isRegularFile == true, values.isSymbolicLink != true, url.pathExtension == "json" {
                        files[BackupCategory.downloads.filePrefix + url.lastPathComponent] = url
                    }
                }
            }
            return files
        }.value
    }

    func prepare(_ snapshot: ReadingBackup, selected: Set<BackupCategory>, secrets: Bool) async throws -> ReadingBackup {
        var backup = snapshot
        backup.documents = snapshot.documents.filter { path, _ in selected.contains { $0.paths.contains(path) } }
        backup.files = snapshot.files.filter { path, _ in
            [BackupCategory.local, .downloads].contains { selected.contains($0) && path.hasPrefix($0.filePrefix) }
        }
        var redacted: [Int64] = []
        let engines = try backup.get([HttpTTS].self, at: "httpTTS.json") ?? []
        let bookSources = try backup.get([BookSource].self, at: "bookSource.json") ?? []
        let rssSources = try backup.get([RssSource].self, at: "rssSources.json") ?? []
        if secrets {
            var credentials: [String: [String: String]] = [:]
            for key in engines.map(\.sourceKey) + bookSources.map(\.bookSourceUrl) + rssSources.map(\.sourceUrl) {
                let values = ["loginInfo", "loginHeader"].reduce(into: [String: String]()) {
                    let value = runtime.get(sourceID: key, key: $1)
                    if !value.isEmpty { $0[$1] = value }
                }
                if !values.isEmpty { credentials[key] = values }
            }
            if !credentials.isEmpty { try backup.set(credentials, at: ReadingBackup.loginPath) }
            let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
            let cookies = try await database.loadBackupCookies()
            let system = HTTPCookieStorage.shared.cookies ?? []
            let web = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            let stored = try (system + web).compactMap { cookie -> Data? in
                guard let properties = cookie.properties else { return nil }
                return try PropertyListSerialization.data(fromPropertyList: Dictionary(uniqueKeysWithValues: properties.map { ($0.key.rawValue, $0.value) }), format: .binary, options: 0)
            }
            try backup.set(BackupCookies(database: cookies, system: stored), at: ReadingBackup.cookiePath)
        } else {
            if selected.contains(.speech) {
                let cleaned = try engines.map { engine in
                    let value = try BackupPrivacy.redact(engine)
                    if try hasCredentials(engine) {
                        redacted.append(engine.id)
                    }
                    return value
                }
                try backup.set(cleaned, at: "httpTTS.json")
            }
            if selected.contains(.sources) { try backup.set(BackupPrivacy.redactRules(bookSources), at: "bookSource.json") }
            if selected.contains(.rss) { try backup.set(BackupPrivacy.redactRules(rssSources), at: "rssSources.json") }
        }
        if var books = try backup.get([Book].self, at: "bookshelf.json") {
            for index in books.indices where books[index].origin == "local" {
                let name = URL(string: books[index].bookUrl)?.lastPathComponent ?? books[index].originName
                books[index].bookUrl = "local://" + ICloudSyncModel.digest(Data(name.utf8))
                if (name as NSString).pathExtension.lowercased() != "txt" { books[index].tocUrl = "" }
                books[index].coverUrl = nil
                books[index].originName = name
            }
            try backup.set(books.filter { $0.origin != "local" }, at: "bookshelf.json")
            let localBooks = books.filter { $0.origin == "local" }
            if !localBooks.isEmpty { try backup.set(localBooks, at: "legado-ios/local-shelf.json") }
        }
        if selected.contains(.downloads) {
            let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
            var chapters: [String: [BookChapter]] = [:]
            for book in library.books where book.origin != "local" {
                let values = try await database.loadChapters(bookURL: book.bookUrl)
                if !values.isEmpty { chapters[book.bookUrl] = values }
            }
            try backup.set(chapters, at: ReadingBackup.directoryPath)
        }
        let contents = Dictionary(uniqueKeysWithValues: selected.compactMap { category in
            backup.count(category).map { (category.rawValue, $0) }
        })
        backup.manifest = .init(appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                                includesSecrets: secrets, contents: contents, redactedSpeechIDs: redacted)
        return backup
    }

    func speechNeedingCredentials(_ engines: [HttpTTS], backup: ReadingBackup, secrets: Bool) throws -> [HttpTTS] {
        let included = backup.manifest?.includesSecrets ?? backup.includesSecrets
        let original = try backup.get([HttpTTS].self, at: "httpTTS.json") ?? []
        var ids = Set(backup.manifest?.redactedSpeechIDs ?? []).intersection(original.map(\.id))
        if !secrets || !included {
            let login = try backup.get([String: [String: String]].self, at: ReadingBackup.loginPath) ?? [:]
            for engine in original {
                let values = login[engine.sourceKey] ?? [:]
                if try BackupPrivacy.hasCredentials(
                    engine, loginInfo: values["loginInfo"] ?? "", loginHeader: values["loginHeader"] ?? ""
                ) {
                    ids.insert(engine.id)
                }
            }
        }
        return try engines.filter { engine in
            try ids.contains(engine.id) && !hasCredentials(engine)
        }
    }

    private func hasCredentials(_ engine: HttpTTS) throws -> Bool {
        try BackupPrivacy.hasCredentials(
            engine, loginInfo: runtime.get(sourceID: engine.sourceKey, key: "loginInfo"),
            loginHeader: runtime.get(sourceID: engine.sourceKey, key: "loginHeader")
        )
    }

    func restore(_ backup: ReadingBackup, selected: Set<BackupCategory>, overwrite: Bool, secrets: Bool) async -> [Result] {
        guard !Self.restoring else {
            return BackupCategory.allCases.filter(selected.contains).map { Result(id: $0, error: "另一份备份正在导入") }
        }
        Self.restoring = true
        let background = AppBackgroundTask(name: "legado-import")
        defer { Self.restoring = false; background.end() }
        var results: [Result] = []
        guard let database = try? LegadoDatabase(url: LegadoDatabase.defaultURL()) else {
            return BackupCategory.allCases.filter(selected.contains).map { Result(id: $0, error: "无法打开数据库") }
        }
        let includeSecrets = secrets && (backup.manifest?.includesSecrets ?? backup.includesSecrets)
        guard var batch = try? ConfigurationRestoreBatch() else {
            return selected.map { Result(id: $0, error: "无法建立恢复暂存目录") }
        }
        defer { batch.close() }
        let manager = FileManager.default
        let localDirectory = library.localFiles.directory
        let replacesShelf = overwrite && selected.contains(.shelf)
            && (backup.documents["bookshelf.json"] != nil || backup.documents["legado-ios/local-shelf.json"] != nil)
        var localURLs: [String: URL] = [:]
        var restoredShelf = false
        for category in [.local] + BackupCategory.allCases.filter({ $0 != .local }) where selected.contains(category) {
            var result = Result(id: category)
            do {
                switch category {
                case .shelf:
                    let existing = library.books
                    let network = try backup.get([Book].self, at: "bookshelf.json")
                    let local = try backup.get([Book].self, at: "legado-ios/local-shelf.json")
                    let incoming = try (network.map { $0 + (local ?? []) } ?? local)?.compactMap { item -> Book? in
                        var book = item
                        guard !book.bookUrl.isEmpty, !book.name.isEmpty, book.durChapterIndex >= 0, book.durChapterPos >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                        if book.origin == "local" {
                            let url = localURLs[book.originName] ?? existing.first(where: {
                                $0.origin == "local" && $0.originName == book.originName && $0.name == book.name
                            }).flatMap { URL(string: $0.bookUrl) }
                            guard let url, url.isFileURL,
                                  localURLs[book.originName] != nil || (!overwrite || !selected.contains(.local)) && manager.fileExists(atPath: url.path) else {
                                result.skipped.append("本地书 / " + book.publicDisplayName)
                                return nil
                            }
                            book.bookUrl = url.absoluteString
                            if url.pathExtension.lowercased() != "txt" { book.tocUrl = "" }
                            book.originName = url.lastPathComponent
                        }
                        return book
                    }
                    let groups = try backup.get([BookGroup].self, at: "bookGroup.json")
                    if let incoming {
                        let books = merged(incoming, existing, overwrite, &result, ReadingBackup.fartherBook)
                        batch.databaseWrites.append { try $0.replaceBooks(books) }
                        try batch.setPreference(nil, key: "pendingBookReadingProgress")
                        restoredShelf = true
                    }
                    if let groups {
                        let groups = ReadingBackup.merge(groups, into: library.groups, overwrite: overwrite)
                        batch.databaseWrites.append { try $0.replaceBookGroups(groups) }
                    }
                case .bookmarks:
                    let incoming = try required([Bookmark].self, backup, "bookmark.json")
                    let bookmarks = merged(incoming, activity.bookmarks, overwrite, &result)
                    batch.databaseWrites.append { try $0.replaceBookmarks(bookmarks) }
                case .history:
                    let incoming = try backup.get([ReadRecord].self, at: "legado-ios/readRecord.json")
                        ?? required([ReadRecord].self, backup, "readRecord.json")
                    let records = merged(incoming, activity.readRecords, overwrite, &result) { old, new in
                        var record = new.lastRead >= old.lastRead ? new : old
                        record.readTime = max(old.readTime, new.readTime)
                        record.dailyReadTimes = old.dailyReadTimes.merging(new.dailyReadTimes, uniquingKeysWith: max)
                        return record
                    }
                    batch.databaseWrites.append { try $0.replaceReadRecords(records) }
                case .sources:
                    var incoming = try required([BookSource].self, backup, "bookSource.json")
                    if !includeSecrets { incoming = try BackupPrivacy.redactRules(incoming) }
                    let restored = try mergedRules(incoming, sources.sources, overwrite, !includeSecrets, &result)
                    try batch.setSources(restored)
                case .rules:
                    let incoming = try required([ReplaceRule].self, backup, "replaceRule.json")
                    try batch.setRules(merged(incoming, rules.rules, overwrite, &result))
                case .toc:
                    let incoming = try required([TxtTocRule].self, backup, "txtTocRule.json")
                    let rules = merged(incoming, try await database.loadTxtTocRules(), overwrite, &result)
                    for rule in rules { _ = try NSRegularExpression(pattern: rule.rule, options: .anchorsMatchLines) }
                    batch.databaseWrites.append { try $0.replaceTxtTocRules(rules) }
                case .rss:
                    var incoming = try backup.get([RssSource].self, at: "rssSources.json")
                    let stars = try backup.get([RssStar].self, at: "rssStar.json")
                    if let values = incoming, !includeSecrets { incoming = try BackupPrivacy.redactRules(values) }
                    if let incoming {
                        let restored = try mergedRules(incoming, rss.sources, overwrite, !includeSecrets, &result)
                        try batch.setRSS(restored)
                    }
                    if let stars {
                        let mergedStars = merged(stars, try await database.loadRssStars(), overwrite, &result)
                        batch.databaseWrites.append { try $0.replaceRssStars(mergedStars) }
                    }
                case .subscriptions:
                    let incoming = try required([RuleSub].self, backup, "sourceSub.json")
                    let mergedSubscriptions = merged(incoming, subscriptions.values, overwrite, &result)
                    batch.databaseWrites.append { try $0.replaceRuleSubs(mergedSubscriptions) }
                case .speech:
                    var incoming = try required([HttpTTS].self, backup, "httpTTS.json")
                    if !includeSecrets { incoming = try incoming.map(BackupPrivacy.redact) }
                    let existing = try await database.loadHttpTTS()
                    let restored = try mergedRules(incoming, existing, overwrite, !includeSecrets, &result)
                    batch.databaseWrites.append { try $0.replaceHttpTTS(restored) }
                case .settings:
                    let settings = try required([String: Data].self, backup, "legado-ios/settings.json")
                    let values = try settings.filter { Self.preferenceKeys.contains($0.key) }.mapValues {
                        guard let entry = try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any],
                              let value = entry["value"] else { throw CocoaError(.fileReadCorruptFile) }
                        return value
                    }
                    let appSettings = try (values[ApplicationSettingsStore.key] as? Data).map {
                        try JSONDecoder().decode(ApplicationSettings.self, from: $0)
                    }
                    result.updated = values.keys.filter { defaults.object(forKey: $0) != nil }.count
                    result.added = values.count - result.updated
                    if let appSettings = appSettings ?? (overwrite ? ApplicationSettings() : nil) {
                        try batch.setPreference(JSONEncoder().encode(appSettings.validated()), key: ApplicationSettingsStore.key)
                    }
                    for key in Self.preferenceKeys where key != ApplicationSettingsStore.key {
                        if let value = values[key] { try batch.setPreference(value, key: key) }
                        else if overwrite { try batch.setPreference(nil, key: key) }
                    }
                case .local:
                    let incoming = backup.files.filter { $0.key.hasPrefix(category.filePrefix) }.values
                    let target = batch.stagingURL()
                    if manager.fileExists(atPath: localDirectory.path) { try manager.copyItem(at: localDirectory, to: target) }
                    let localStage = LocalFileService(directory: target)
                    let files = incoming.sorted { $0.path < $1.path }
                    for url in files {
                        _ = try await Task.detached(priority: .utility) { try LocalBookService.live().openFile(at: url) }.value
                    }
                    let restored = try await localStage.restoreBackupFiles(files, overwrite: overwrite)
                    if overwrite, !replacesShelf {
                        for book in library.books where book.origin == "local" {
                            guard let file = URL(string: book.bookUrl), file.isFileURL,
                                  file.deletingLastPathComponent().standardizedFileURL.path == localDirectory.path else { continue }
                            let kept = target.appendingPathComponent(file.lastPathComponent)
                            if !manager.fileExists(atPath: kept.path), manager.fileExists(atPath: file.path) {
                                try manager.copyItem(at: file, to: kept)
                            }
                        }
                    }
                    localURLs = restored.urls.mapValues { localDirectory.appendingPathComponent($0.lastPathComponent) }
                    batch.install(target, at: localDirectory)
                    result.added = localURLs.count - restored.unchanged
                    result.updated = restored.unchanged
                case .downloads:
                    let incoming = backup.files.filter { $0.key.hasPrefix(category.filePrefix) }.values
                    let target = batch.stagingURL()
                    if !overwrite, manager.fileExists(atPath: Self.downloads.path) {
                        try manager.copyItem(at: Self.downloads, to: target)
                    }
                    let cache = ChapterContentCache(directory: target, downloadsDirectory: target)
                    let counts = try await cache.restoreDownloads(from: Array(incoming), overwrite: overwrite)
                    batch.install(target, at: Self.downloads)
                    result.added = counts.added
                    result.updated = counts.updated
                    let chapters = try backup.get([String: [BookChapter]].self, at: ReadingBackup.directoryPath) ?? [:]
                    batch.databaseWrites.append { connection in
                        let shelf = Set(try connection.loadBooks().map(\.bookUrl))
                        for (bookURL, values) in chapters where shelf.contains(bookURL) && !values.isEmpty {
                            if try connection.loadChapters(bookURL: bookURL).isEmpty {
                                try connection.replaceChapters(values, bookURL: bookURL)
                            }
                        }
                    }
                }
            } catch {
                result.error = error.localizedDescription
            }
            results.append(result)
        }
        if let failure = results.first(where: { $0.error != nil })?.error {
            return results.map { Result(id: $0.id, error: $0.error ?? "整份备份未恢复：\(failure)") }
        }
        do {
            if includeSecrets {
                let login = try backup.get([String: [String: String]].self, at: ReadingBackup.loginPath) ?? [:]
                let allowed = try credentialKeys(backup, selected: selected, results: results)
                batch.manifest.login = login.filter { allowed.contains($0.key) }.mapValues {
                    $0.filter { $0.key == "loginInfo" || $0.key == "loginHeader" }
                }
                if let cookies = try backup.get(BackupCookies.self, at: ReadingBackup.cookiePath) {
                    for data in cookies.system { _ = try ConfigurationRestoreBatch.decodeCookie(data) }
                    batch.manifest.systemCookies = cookies.system
                    batch.databaseWrites.append { database in
                        for cookie in cookies.database { try database.putCookie(cookie) }
                    }
                }
            }
            try await batch.commit(database)
        } catch {
            return results.map { Result(id: $0.id, error: error.localizedDescription) }
        }
        await library.reloadAfterShelfRestore(resetPendingProgress: restoredShelf)
        await sources.load(force: true)
        await rules.load()
        await activity.load()
        await rss.load()
        await subscriptions.load()
        NotificationCenter.default.post(name: .legadoConfigurationChanged, object: nil)
        return results.sorted { lhs, rhs in
            BackupCategory.allCases.firstIndex(of: lhs.id)! < BackupCategory.allCases.firstIndex(of: rhs.id)!
        }
    }

    private func credentialKeys(_ backup: ReadingBackup, selected: Set<BackupCategory>, results: [Result]) throws -> Set<String> {
        let completed = Set(results.filter { $0.error == nil }.map(\.id)).intersection(selected)
        var keys = Set<String>()
        if completed.contains(.speech) { keys.formUnion(try backup.get([HttpTTS].self, at: "httpTTS.json")?.map(\.sourceKey) ?? []) }
        if completed.contains(.sources) { keys.formUnion(try backup.get([BookSource].self, at: "bookSource.json")?.map(\.bookSourceUrl) ?? []) }
        if completed.contains(.rss) { keys.formUnion(try backup.get([RssSource].self, at: "rssSources.json")?.map(\.sourceUrl) ?? []) }
        return keys
    }

    private func required<T: Decodable>(_ type: T.Type, _ backup: ReadingBackup, _ path: String) throws -> T {
        guard let value = try backup.get(type, at: path) else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    private func mergedRules<T: Codable & Equatable & Identifiable>(_ incoming: [T], _ current: [T], _ overwrite: Bool,
                                                                    _ redacted: Bool, _ result: inout Result) throws -> [T] {
        guard redacted, !overwrite else { return merged(incoming, current, overwrite, &result) }
        let existing = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let unique = ReadingBackup.merge(incoming, into: [T]())
        let restored = try unique.map { incoming in
            try existing[incoming.id].map { try BackupPrivacy.mergeRedacted(incoming, with: $0) } ?? incoming
        }
        result.unchanged += restored.filter { existing[$0.id] == $0 }.count
        let values = merged(restored, current, false, &result)
        result.updated -= result.unchanged
        return values
    }

    private func merged<T: Identifiable>(_ incoming: [T], _ current: [T], _ overwrite: Bool, _ result: inout Result,
                                         _ choose: (T, T) -> T = { _, new in new }) -> [T] {
        let ids = overwrite ? [] : Set(current.map(\.id))
        let incomingIDs = Set(incoming.map(\.id))
        result.updated += incomingIDs.intersection(ids).count
        result.added += incomingIDs.subtracting(ids).count
        return ReadingBackup.merge(incoming, into: current, overwrite: overwrite, choose: choose)
    }
}

private struct BackupCookies: Codable {
    let database: [LegadoCookie]
    let system: [Data]
}

private struct AndroidReadRecord: Encodable {
    let deviceId: String
    let bookName: String
    let readTime: Int64
    let lastRead: Int64
}

@MainActor
struct ConfigurationRestoreBatch {
    typealias Write = @Sendable (isolated LegadoDatabase) throws -> Void

    struct FileChange: Codable {
        let staged: String?
        let destination: URL
    }

    struct Manifest: Codable {
        let id: String
        var files: [FileChange] = []
        var preferenceValues: [String: Data] = [:]
        var removedPreferences: Set<String> = []
        var login: [String: [String: String]] = [:]
        var systemCookies: [Data] = []
    }

    private nonisolated static let key = "legado.system.pending-configuration-restore"
    private static var root: URL {
        LegadoDatabase.defaultURL().deletingLastPathComponent().appendingPathComponent(".ConfigurationRestore")
    }
    private static var inProgress = false
    private let directory: URL
    var manifest: Manifest
    var databaseWrites: [Write] = []

    init() throws {
        guard !Self.inProgress else { throw CocoaError(.fileWriteFileExists) }
        Self.inProgress = true
        let id = UUID().uuidString
        directory = Self.root.appendingPathComponent(id, isDirectory: true)
        manifest = Manifest(id: id)
        do { try Self.prepareDirectory(directory) }
        catch { Self.inProgress = false; throw error }
    }

    static func extractionDirectory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func prepareDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try? directory.setResourceValues(attributes)
    }

    func stagingURL() -> URL { directory.appendingPathComponent(UUID().uuidString) }

    mutating func install(_ staged: URL?, at destination: URL) {
        manifest.files.append(FileChange(staged: staged?.lastPathComponent, destination: destination))
    }

    mutating func setSources(_ values: [BookSource]) throws {
        let issues = values.flatMap(BookSourceValidator.validate).filter { $0.severity == .error }
        guard issues.isEmpty else { throw BookSourceImportError.invalidSources(issues) }
        let sorted = values.sorted { $0.customOrder == $1.customOrder ? $0.id < $1.id : $0.customOrder < $1.customOrder }
        databaseWrites.append { try $0.replaceBookSources(sorted) }
    }

    mutating func setRules(_ values: [ReplaceRule]) throws {
        for rule in values { try ReplaceRuleValidator.validate(rule) }
        let staged = stagingURL()
        let sorted = values.sorted { $0.sortOrder == $1.sortOrder ? $0.id < $1.id : $0.sortOrder < $1.sortOrder }
        try JSONEncoder().encode(sorted).write(to: staged, options: .atomic)
        install(staged, at: LegadoDatabase.defaultURL().deletingLastPathComponent().appendingPathComponent("replace-rules.json"))
    }

    mutating func setRSS(_ values: [RssSource]) throws {
        let sorted = try RSSSourceImporter().decode(JSONEncoder().encode(values)).sources.sorted {
            $0.customOrder == $1.customOrder ? $0.id < $1.id : $0.customOrder < $1.customOrder
        }
        databaseWrites.append { try $0.replaceRssSources(sorted) }
    }

    mutating func setPreference(_ value: Any?, key: String) throws {
        if let value {
            manifest.preferenceValues[key] = try PropertyListSerialization.data(
                fromPropertyList: ["value": value], format: .binary, options: 0
            )
            manifest.removedPreferences.remove(key)
        } else {
            manifest.preferenceValues.removeValue(forKey: key)
            manifest.removedPreferences.insert(key)
        }
    }

    func close() {
        Self.inProgress = false
        if !FileManager.default.fileExists(atPath: directory.appendingPathComponent("pending.json").path) {
            try? FileManager.default.removeItem(at: directory)
            _ = rmdir(Self.root.path)
        }
    }

    func commit(_ database: LegadoDatabase) async throws {
        let marker = directory.appendingPathComponent("pending.json")
        try JSONEncoder().encode(manifest).write(to: marker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let id = manifest.id
        let writes = databaseWrites
        do {
            try await database.applyBatch { connection in
                guard try connection.cacheValue(for: Self.key, now: 0) == nil else {
                    throw CocoaError(.fileWriteFileExists)
                }
                for write in writes { try write(connection) }
                try connection.putCache(LegadoCache(key: Self.key, value: id))
                #if DEBUG
                LegadoDatabase.interruptionCheckpoint("restore-before-commit")
                #endif
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        #if DEBUG
        LegadoDatabase.interruptionCheckpoint("restore-after-commit")
        #endif
        try await Self.finish(manifest, directory: directory, database: database)
    }

    static func recover() async throws {
        guard !inProgress, FileManager.default.fileExists(atPath: root.path) else { return }
        inProgress = true
        defer { inProgress = false }
        let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
        let pending = try await database.cacheValue(for: key, now: 0)
        if let pending {
            guard UUID(uuidString: pending) != nil else { throw CocoaError(.fileReadCorruptFile) }
            let directory = root.appendingPathComponent(pending, isDirectory: true)
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("pending.json")))
            guard manifest.id == pending else { throw CocoaError(.fileReadCorruptFile) }
            try await finish(manifest, directory: directory, database: database)
        }
        let items = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for item in items where UUID(uuidString: item.lastPathComponent) != nil {
            try FileManager.default.removeItem(at: item)
        }
        _ = rmdir(root.path)
        if pending != nil || !items.isEmpty {
            Logger(subsystem: "com.epiboly.legado", category: "restore").notice("Recovered interrupted configuration restore")
            DiagnosticLog.shared.record(.warning, category: "数据恢复", message: "已处理上次中断的配置恢复")
        }
    }

    private static func finish(_ manifest: Manifest, directory: URL, database: LegadoDatabase) async throws {
        try await Task.detached(priority: .utility) {
            let manager = FileManager.default
            let scratch = directory.appendingPathComponent("replacement")
            for file in manifest.files {
                guard let name = file.staged else {
                    if manager.fileExists(atPath: file.destination.path) { try manager.removeItem(at: file.destination) }
                    continue
                }
                if manager.fileExists(atPath: scratch.path) { try manager.removeItem(at: scratch) }
                try manager.copyItem(at: directory.appendingPathComponent(name), to: scratch)
                try manager.createDirectory(at: file.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if manager.fileExists(atPath: file.destination.path) {
                    guard renameatx_np(AT_FDCWD, scratch.path, AT_FDCWD, file.destination.path, UInt32(RENAME_SWAP)) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                } else {
                    try manager.moveItem(at: scratch, to: file.destination)
                }
            }
        }.value
        if !manifest.preferenceValues.isEmpty || !manifest.removedPreferences.isEmpty {
            let preferences = try manifest.preferenceValues.mapValues { data in
                guard let entry = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let value = entry["value"] else { throw CocoaError(.fileReadCorruptFile) }
                return value
            }
            CFPreferencesSetMultiple(preferences as CFDictionary, Array(manifest.removedPreferences) as CFArray,
                                     kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication) else { throw CocoaError(.fileWriteUnknown) }
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        }
        for (id, values) in manifest.login {
            for (key, value) in values { BookSourceRuntimeStore.shared.put(sourceID: id, key: key, value: value) }
        }
        for data in manifest.systemCookies {
            let cookie = try decodeCookie(data)
            HTTPCookieStorage.shared.setCookie(cookie)
            await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
        }
        try await database.deleteCache(key)
        try? FileManager.default.removeItem(at: directory)
    }

    static func decodeCookie(_ data: Data) throws -> HTTPCookie {
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let cookie = HTTPCookie(properties: Dictionary(uniqueKeysWithValues: values.map {
                  (HTTPCookiePropertyKey(rawValue: $0.key), $0.value)
              })) else { throw CocoaError(.fileReadCorruptFile) }
        return cookie
    }
}
