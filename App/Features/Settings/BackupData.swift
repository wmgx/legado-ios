import Foundation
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
                books[index].tocUrl = ""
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
        defer { Self.restoring = false }
        var results: [Result] = []
        guard let database = try? LegadoDatabase(url: LegadoDatabase.defaultURL()) else {
            return BackupCategory.allCases.filter(selected.contains).map { Result(id: $0, error: "无法打开数据库") }
        }
        let includeSecrets = secrets && (backup.manifest?.includesSecrets ?? backup.includesSecrets)
        var localURLs: [String: URL] = [:]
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
                            guard let url, url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
                                result.skipped.append("本地书 / " + book.name)
                                return nil
                            }
                            book.bookUrl = url.absoluteString
                            book.tocUrl = ""
                            book.originName = url.lastPathComponent
                        }
                        return book
                    }
                    let groups = try backup.get([BookGroup].self, at: "bookGroup.json")
                    await library.applyBackupShelf(
                        books: incoming.map { merged($0, existing, overwrite, &result, ReadingBackup.fartherBook) },
                        groups: groups.map { ReadingBackup.merge($0, into: library.groups, overwrite: overwrite) }
                    )
                    if let error = library.errorMessage { throw LocalFileError.saveFailed(error) }
                case .bookmarks:
                    let incoming = try required([Bookmark].self, backup, "bookmark.json")
                    try await activity.applySyncedActivity(
                        bookmarks: merged(incoming, activity.bookmarks, overwrite, &result), records: activity.readRecords
                    )
                case .history:
                    let incoming = try backup.get([ReadRecord].self, at: "legado-ios/readRecord.json")
                        ?? required([ReadRecord].self, backup, "readRecord.json")
                    let records = merged(incoming, activity.readRecords, overwrite, &result) { old, new in
                        var record = new.lastRead >= old.lastRead ? new : old
                        record.readTime = max(old.readTime, new.readTime)
                        record.dailyReadTimes = old.dailyReadTimes.merging(new.dailyReadTimes, uniquingKeysWith: max)
                        return record
                    }
                    try await activity.applySyncedActivity(bookmarks: activity.bookmarks, records: records)
                case .sources:
                    var incoming = try required([BookSource].self, backup, "bookSource.json")
                    if !includeSecrets { incoming = try BackupPrivacy.redactRules(incoming) }
                    let restored = try mergedRules(incoming, sources.sources, overwrite, !includeSecrets, &result)
                    if restored != sources.sources { try await sources.applySyncedSources(restored) }
                case .rules:
                    let incoming = try required([ReplaceRule].self, backup, "replaceRule.json")
                    try await rules.applySyncedRules(merged(incoming, rules.rules, overwrite, &result))
                case .toc:
                    let incoming = try required([TxtTocRule].self, backup, "txtTocRule.json")
                    try await database.replaceTxtTocRules(merged(incoming, try await database.loadTxtTocRules(), overwrite, &result))
                case .rss:
                    var incoming = try backup.get([RssSource].self, at: "rssSources.json")
                    let stars = try backup.get([RssStar].self, at: "rssStar.json")
                    if let values = incoming, !includeSecrets { incoming = try BackupPrivacy.redactRules(values) }
                    if let incoming {
                        let restored = try mergedRules(incoming, rss.sources, overwrite, !includeSecrets, &result)
                        if restored != rss.sources { try await rss.applySyncedSources(restored) }
                    }
                    if let stars {
                        try await database.replaceRssStars(merged(stars, try await database.loadRssStars(), overwrite, &result))
                        await rss.load()
                    }
                case .subscriptions:
                    let incoming = try required([RuleSub].self, backup, "sourceSub.json")
                    try await database.replaceRuleSubs(merged(incoming, subscriptions.values, overwrite, &result))
                    await subscriptions.load()
                case .speech:
                    var incoming = try required([HttpTTS].self, backup, "httpTTS.json")
                    if !includeSecrets { incoming = try incoming.map(BackupPrivacy.redact) }
                    let existing = try await database.loadHttpTTS()
                    let restored = try mergedRules(incoming, existing, overwrite, !includeSecrets, &result)
                    if restored != existing || overwrite { try await database.replaceHttpTTS(restored) }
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
                    if let appSettings { try ApplicationSettingsStore.shared.save(appSettings) }
                    for key in Self.preferenceKeys where key != ApplicationSettingsStore.key {
                        if let value = values[key] { defaults.set(value, forKey: key) }
                        else if overwrite { defaults.removeObject(forKey: key) }
                    }
                    if overwrite, appSettings == nil { try ApplicationSettingsStore.shared.save(.init()) }
                case .local:
                    let incoming = backup.files.filter { $0.key.hasPrefix(category.filePrefix) }.values
                    let restored = try await library.localFiles.restoreBackupFiles(incoming.sorted { $0.path < $1.path }, overwrite: overwrite)
                    localURLs = restored.urls
                    result.added = localURLs.count - restored.unchanged
                    result.updated = restored.unchanged
                case .downloads:
                    let incoming = backup.files.filter { $0.key.hasPrefix(category.filePrefix) }.values
                    let cache = BookDownloadModel.shared.cache
                    let counts = try await cache.restoreDownloads(from: Array(incoming), overwrite: overwrite)
                    result.added = counts.added
                    result.updated = counts.updated
                    let chapters = try backup.get([String: [BookChapter]].self, at: ReadingBackup.directoryPath) ?? [:]
                    for (bookURL, values) in chapters where try await database.loadChapters(bookURL: bookURL).isEmpty {
                        try await database.replaceChapters(values, bookURL: bookURL)
                    }
                }
            } catch {
                result.error = error.localizedDescription
            }
            results.append(result)
        }
        if includeSecrets {
            do {
                let login = try backup.get([String: [String: String]].self, at: ReadingBackup.loginPath) ?? [:]
                let allowed = try credentialKeys(backup, selected: selected, results: results)
                for (id, values) in login where allowed.contains(id) {
                    for (key, value) in values where key == "loginInfo" || key == "loginHeader" {
                        runtime.put(sourceID: id, key: key, value: value)
                    }
                }
                if let cookies = try backup.get(BackupCookies.self, at: ReadingBackup.cookiePath) {
                    for cookie in cookies.database { try await database.putCookie(cookie) }
                    for data in cookies.system {
                        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                              let cookie = HTTPCookie(properties: Dictionary(uniqueKeysWithValues: values.map { (HTTPCookiePropertyKey(rawValue: $0.key), $0.value) })) else { continue }
                        HTTPCookieStorage.shared.setCookie(cookie)
                        await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
                    }
                }
            } catch {
                if let index = results.firstIndex(where: { [.speech, .sources, .rss].contains($0.id) }) ?? results.indices.first {
                    results[index].error = "登录信息恢复失败"
                }
            }
        }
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
