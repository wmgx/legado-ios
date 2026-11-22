import Foundation
import ZIPFoundation

public enum BackupCategory: String, CaseIterable, Identifiable, Sendable {
    case shelf = "书架", bookmarks = "书签", history = "阅读记录", sources = "书源"
    case rules = "净化规则", toc = "TXT 目录规则", rss = "RSS 源", subscriptions = "规则订阅"
    case speech = "朗读服务", settings = "设置", local = "本地书文件", downloads = "已下载正文"

    public var id: String { rawValue }
    public var paths: [String] {
        switch self {
        case .shelf: ["bookshelf.json", "bookGroup.json", "legado-ios/local-shelf.json"]
        case .bookmarks: ["bookmark.json"]
        case .history: ["readRecord.json", "legado-ios/readRecord.json"]
        case .sources: ["bookSource.json"]
        case .rules: ["replaceRule.json"]
        case .toc: ["txtTocRule.json"]
        case .rss: ["rssSources.json", "rssStar.json"]
        case .subscriptions: ["sourceSub.json"]
        case .speech: ["httpTTS.json"]
        case .settings: ["legado-ios/settings.json"]
        case .local, .downloads: []
        }
    }
    public var filePrefix: String {
        self == .local ? "legado-ios/files/books/" : "legado-ios/files/downloads/"
    }
}

public struct ReadingBackup: Sendable {
    public static let manifestPath = "legado-ios/manifest.json"
    public static let loginPath = "legado-ios/login.json"
    public static let cookiePath = "legado-ios/cookies.json"
    public static let directoryPath = "legado-ios/chapters.json"

    public struct Manifest: Codable, Sendable {
        public var format = 1
        public var app = "小浣熊阅读"
        public var appVersion: String
        public var createdAt: Date
        public var includesSecrets: Bool
        public var contents: [String: Int]
        public var redactedSpeechIDs: [Int64]?

        public init(appVersion: String, createdAt: Date = Date(), includesSecrets: Bool, contents: [String: Int], redactedSpeechIDs: [Int64]) {
            self.appVersion = appVersion
            self.createdAt = createdAt
            self.includesSecrets = includesSecrets
            self.contents = contents
            self.redactedSpeechIDs = redactedSpeechIDs
        }
    }

    public var documents: [String: Data] = [:]
    public var files: [String: URL] = [:]
    public var manifest: Manifest?
    public var skipped: [String] = []
    private var hasInlineSecrets = false
    public var includesSecrets: Bool {
        hasInlineSecrets || manifest?.includesSecrets == true || documents[Self.loginPath] != nil || documents[Self.cookiePath] != nil
    }

    public init() {}

    public mutating func set<T: Encodable>(_ value: T, at path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        documents[path] = try encoder.encode(value)
    }

    public func get<T: Decodable>(_ type: T.Type, at path: String) throws -> T? {
        try documents[path].map { try JSONDecoder().decode(type, from: $0) }
    }

    public func count(_ category: BackupCategory) -> Int? {
        if category == .local || category == .downloads {
            let count = files.keys.filter { $0.hasPrefix(category.filePrefix) }.count
            return count > 0 ? count : nil
        }
        func count(at path: String) -> Int? {
            guard let data = documents[path], let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
            return (value as? [Any])?.count ?? (value as? [String: Any])?.count
        }
        let counts = category.paths.compactMap(count(at:))
        guard let first = counts.first else { return nil }
        if category == .shelf, let books = count(at: "bookshelf.json") {
            return books + (count(at: "legado-ios/local-shelf.json") ?? 0)
        }
        return category == .rss ? counts.reduce(0, +) : first
    }

    private mutating func validate() throws {
        _ = try get([Book].self, at: "bookshelf.json")
        _ = try get([Book].self, at: "legado-ios/local-shelf.json")
        _ = try get([BookGroup].self, at: "bookGroup.json")
        _ = try get([Bookmark].self, at: "bookmark.json")
        _ = try get([ReadRecord].self, at: "readRecord.json")
        _ = try get([ReadRecord].self, at: "legado-ios/readRecord.json")
        _ = try get([ReplaceRule].self, at: "replaceRule.json")
        _ = try get([TxtTocRule].self, at: "txtTocRule.json")
        _ = try get([RuleSub].self, at: "sourceSub.json")
        _ = try get([RssStar].self, at: "rssStar.json")
        _ = try get([String: Data].self, at: "legado-ios/settings.json")
        let engines = try get([HttpTTS].self, at: "httpTTS.json") ?? []
        let sources = try get([BookSource].self, at: "bookSource.json") ?? []
        let rss = try get([RssSource].self, at: "rssSources.json") ?? []
        if manifest == nil {
            hasInlineSecrets = try engines.map(BackupPrivacy.redact) != engines
                || BackupPrivacy.redactRules(sources) != sources
                || BackupPrivacy.redactRules(rss) != rss
        }
    }

    public func write(to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        var documents = documents
        if let manifest {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            documents[Self.manifestPath] = try encoder.encode(manifest)
        }
        for (path, data) in documents.sorted(by: { $0.key < $1.key }) {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                position, size in data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        for (path, file) in files.sorted(by: { $0.key < $1.key }) {
            try archive.addEntry(with: path, fileURL: file, compressionMethod: .deflate)
        }
    }

    public static func read(from url: URL, extractingTo directory: URL) throws -> Self {
        let archive = try Archive(url: url, accessMode: .read)
        var result = Self()
        let documents = Set(BackupCategory.allCases.flatMap(\.paths) + [manifestPath, loginPath, cookiePath, directoryPath])
        var seen = Set<String>()
        var androidSettings: [String: Data] = [:]
        for entry in archive {
            let path = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if entry.type == .directory { continue }
            guard entry.type == .file, path == entry.path, seen.insert(path).inserted else { throw CocoaError(.fileReadCorruptFile) }
            if documents.contains(path) || path == "config.xml" {
                guard entry.uncompressedSize <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                var data = Data()
                let crc = try archive.extract(entry) { data.append($0) }
                guard crc == entry.checksum else { throw CocoaError(.fileReadCorruptFile) }
                if path == manifestPath {
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let manifest = try decoder.decode(Manifest.self, from: data)
                    guard manifest.format == 1, manifest.app == "小浣熊阅读" else { throw CocoaError(.fileReadUnsupportedScheme) }
                    result.manifest = manifest
                } else if path == "config.xml" {
                    let preferences = AndroidBackupPreferences()
                    let parser = XMLParser(data: data)
                    parser.shouldResolveExternalEntities = false
                    parser.delegate = preferences
                    guard parser.parse() else { throw CocoaError(.fileReadCorruptFile) }
                    result.skipped += preferences.unsupported.map { "config.xml / " + $0 }
                    androidSettings = try preferences.booleans.mapValues {
                        try PropertyListSerialization.data(fromPropertyList: ["value": $0], format: .binary, options: 0)
                    }
                } else {
                    result.documents[path] = data
                }
            } else if [BackupCategory.local, .downloads].contains(where: { path.hasPrefix($0.filePrefix) }) {
                let parts = path.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 4, let name = parts.last, !name.isEmpty, name != ".", name != "..",
                      !name.contains("\\"), !name.contains("\0") else { throw CocoaError(.fileReadCorruptFile) }
                if path.hasPrefix(BackupCategory.downloads.filePrefix),
                   entry.uncompressedSize > UInt64(ChapterContentCache.maximumEntryBytes) {
                    throw CocoaError(.fileReadTooLarge)
                }
                let target = directory.appendingPathComponent(path)
                let crc = try archive.extract(entry, to: target)
                guard crc == entry.checksum else { throw CocoaError(.fileReadCorruptFile) }
                result.files[path] = target
            } else {
                result.skipped.append(path)
            }
        }
        if result.manifest == nil, !androidSettings.isEmpty, result.documents["legado-ios/settings.json"] == nil {
            try result.set(androidSettings, at: "legado-ios/settings.json")
        }
        try result.validate()
        guard BackupCategory.allCases.contains(where: { result.count($0) != nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return result
    }

    public static func merge<T: Identifiable>(_ incoming: [T], into current: [T], overwrite: Bool = false,
                                               choose: (T, T) -> T = { _, remote in remote }) -> [T] {
        var result = overwrite ? [] : current
        var indexes = Dictionary(result.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, last in last })
        for item in incoming {
            if let index = indexes[item.id] { result[index] = choose(result[index], item) }
            else { indexes[item.id] = result.count; result.append(item) }
        }
        return result
    }

    public static func fartherBook(_ local: Book, _ remote: Book) -> Book {
        func epubProgress(_ book: Book) -> Double {
            guard let text = book.readConfig?.epubLocation,
                  let locator = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let locations = locator["locations"] as? [String: Any],
                  let number = (locations["progression"] ?? locations["totalProgression"]) as? Double,
                  (0...1).contains(number) else { return 0 }
            return number
        }
        let localPosition = (local.durChapterIndex, local.durChapterPos, epubProgress(local), local.durChapterTime)
        let remotePosition = (remote.durChapterIndex, remote.durChapterPos, epubProgress(remote), remote.durChapterTime)
        var chosen = localPosition > remotePosition ? local : remote
        if chosen.origin == local.origin {
            if remote.origin == local.origin, remote.totalChapterNum == local.totalChapterNum {
                chosen.latestChapterTime = max(local.latestChapterTime, remote.latestChapterTime)
            }
            chosen.lastCheckCount = local.lastCheckCount
            chosen.lastCheckTime = local.lastCheckTime
        }
        chosen.isPrivate = local.isPrivate || remote.isPrivate
        let read = Set((local.readConfig?.readChapterTitles ?? []) + (remote.readConfig?.readChapterTitles ?? []))
        if !read.isEmpty {
            if chosen.readConfig == nil { chosen.readConfig = BookReadConfig() }
            chosen.readConfig?.readChapterTitles = read.sorted()
        }
        return chosen
    }
}

private final class AndroidBackupPreferences: NSObject, XMLParserDelegate {
    var unsupported: [String] = []
    var booleans: [String: Bool] = [:]
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        guard let name = attributeDict["name"] else { return }
        if elementName == "boolean", ["enableReadRecord", "onlyUpdateRead"].contains(name),
           let value = attributeDict["value"], ["true", "false"].contains(value) {
            booleans[name] = value == "true"
        } else {
            unsupported.append(name)
        }
    }
}

public enum BackupPrivacy {
    public static func redact(_ engine: HttpTTS) throws -> HttpTTS {
        try transform(engine, replacing: { _, _ in "" })
    }

    public static func mergeRedacted<T: Codable & Equatable>(_ incoming: T, with local: T) throws -> T {
        if try transform(local, replacing: { _, _ in "" }) == incoming { return local }
        return try transform(incoming, local: local, replacing: restoreBlank)
    }

    public static func hasCredentials(_ engine: HttpTTS, loginInfo: String = "", loginHeader: String = "") throws -> Bool {
        var found = false
        let inspect: Replace = { value, _ in
            if let text = value as? String {
                found = found || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } else if value is NSNumber {
                found = true
            }
            return value
        }
        _ = try transform(engine, replacing: inspect)
        if !found, let login = parseJSON(loginInfo) {
            _ = try transformJSON(login, local: nil, replacing: inspect)
            if !found { _ = try transformJSON(login, local: nil, headers: true, replacing: inspect) }
        }
        if !found, let headers = parseJSON(loginHeader) {
            _ = try transformJSON(headers, local: nil, headers: true, replacing: inspect)
        }
        return found
    }

    private typealias Replace = (Any, Any?) -> Any

    private static func restoreBlank(_ value: Any, _ local: Any?) -> Any {
        guard let text = value as? String, text.isEmpty, let local, !(local is NSNull) else { return value }
        if let previous = local as? String, isScript(previous) || previous.contains("{{") { return value }
        return local
    }

    static func sensitive(_ key: String, headers: Bool = false) -> Bool {
        let terms = headers ? ["key", "token", "secret", "authorization"] : ["key", "token", "secret", "sign"]
        let name = key.lowercased()
        return (headers && ["cookie", "set-cookie"].contains(name)) || terms.contains { name.contains($0) }
    }

    private static func requestParts(_ text: String) -> (url: String, separator: String, options: String?) {
        guard let range = text.range(of: #",\s*\{"#, options: .regularExpression),
              let start = text[range].firstIndex(of: "{") else { return (text, "", nil) }
        return (String(text[..<range.lowerBound]), String(text[range.lowerBound..<start]), String(text[start...]))
    }

    private static func querySecrets(_ url: String) throws -> [(name: String, value: Range<String.Index>)] {
        guard url.range(of: #"<js>|@js:"#, options: [.caseInsensitive, .regularExpression]) == nil else { return [] }
        let pattern = try NSRegularExpression(pattern: #"\{\{[\s\S]*?\}\}|[?&#]"#)
        let range = NSRange(url.startIndex..<url.endIndex, in: url)
        var parameterStart: String.Index?
        var values: [(name: String, value: Range<String.Index>)] = []
        func markValue(before end: String.Index) {
            guard let start = parameterStart, let equal = url[start..<end].firstIndex(of: "=") else { return }
            let encodedName = String(url[start..<equal])
            let name = encodedName.removingPercentEncoding ?? encodedName
            let value = url.index(after: equal)..<end
            if sensitive(name), !url[value].contains("{{") { values.append((name, value)) }
        }
        var fragment = false
        for match in pattern.matches(in: url, range: range) {
            guard let token = Range(match.range, in: url) else { continue }
            switch url[token] {
            case "?" where parameterStart == nil:
                parameterStart = token.upperBound
            case "&" where parameterStart != nil:
                markValue(before: token.lowerBound)
                parameterStart = token.upperBound
            case "#":
                markValue(before: token.lowerBound)
                fragment = true
            default:
                continue
            }
            if fragment { break }
        }
        if !fragment { markValue(before: url.endIndex) }
        return values
    }

    private static func request(_ text: String, local: String?, replacing: Replace) throws -> String {
        guard !isScript(text) else { return text }
        let parts = requestParts(text)
        guard parts.url.range(of: #"<js>|@js:"#, options: [.caseInsensitive, .regularExpression]) == nil else { return text }
        let previous = local.map(requestParts)
        var previousValues: [String: [String]] = [:]
        if let url = previous?.url {
            for (name, range) in try querySecrets(url) { previousValues[name, default: []].append(String(url[range])) }
        }
        var positions: [String: Int] = [:]
        var cleaned = ""
        var cursor = parts.url.startIndex
        for (name, range) in try querySecrets(parts.url) {
            let index = positions[name, default: 0]
            let values = previousValues[name, default: []]
            let original = String(parts.url[range])
            cleaned += parts.url[cursor..<range.lowerBound]
            cleaned += replacing(original, values.indices.contains(index) ? values[index] : nil) as? String ?? original
            positions[name] = index + 1
            cursor = range.upperBound
        }
        cleaned += parts.url[cursor...]
        guard let options = parts.options else { return cleaned }
        return cleaned + parts.separator + (try json(options, local: previous?.options, replacing: replacing))
    }

    private static func parseJSON(_ text: String) -> Any? {
        guard !isScript(text),
              let value = (try? JSONSerialization.jsonObject(with: Data(text.utf8)))
                ?? (try? LegadoURLBuilder.decodeLenientJSON(text).foundationObject),
              JSONSerialization.isValidJSONObject(value) else { return nil }
        return value
    }

    private static func json(_ text: String, local: String? = nil, headers: Bool = false, replacing: Replace) throws -> String {
        guard let value = parseJSON(text) else { return text }
        let cleaned = try transformJSON(value, local: local.flatMap(parseJSON), headers: headers, replacing: replacing)
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        let original = try JSONSerialization.data(withJSONObject: value, options: options)
        let output = try JSONSerialization.data(withJSONObject: cleaned, options: options)
        return original == output ? text : String(decoding: output, as: UTF8.self)
    }

    private static func transformJSON(_ value: Any, local: Any?, headers: Bool = false, replacing: Replace) throws -> Any {
        if let object = value as? [String: Any] {
            let previous = local as? [String: Any] ?? [:]
            var result = object
            for (key, item) in object {
                let name = key.lowercased()
                let old = previous[key] ?? (headers ? previous.first { $0.key.lowercased() == name }?.value : nil)
                if let text = item as? String, isScript(text) { continue }
                if sensitive(key, headers: headers) {
                    result[key] = replacing(item, old)
                } else if name == "headers" || name == "header" {
                    if let text = item as? String {
                        let oldText = old as? String ?? (old.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }).map { String(decoding: $0, as: UTF8.self) }
                        result[key] = try json(text, local: oldText, headers: true, replacing: replacing)
                    } else {
                        let oldHeaders = (old as? String).flatMap(parseJSON) ?? old
                        result[key] = try transformJSON(item, local: oldHeaders, headers: true, replacing: replacing)
                    }
                } else if ["body", "loginui"].contains(name), let text = item as? String {
                    result[key] = try json(text, local: old as? String, replacing: replacing)
                } else if ["url", "loginurl", "searchurl", "exploreurl"].contains(name), let text = item as? String {
                    result[key] = try request(text, local: old as? String, replacing: replacing)
                } else {
                    result[key] = try transformJSON(item, local: old, headers: headers, replacing: replacing)
                }
            }
            if let name = object["name"] as? String, sensitive(name), let value = object["default"] {
                result["default"] = replacing(value, previous["default"])
            }
            return result
        }
        if let items = value as? [Any] {
            let previous = local as? [Any] ?? []
            return try items.enumerated().map { index, item in
                let old: Any?
                if let name = (item as? [String: Any])?["name"] as? String {
                    old = previous.first { ($0 as? [String: Any])?["name"] as? String == name }
                } else {
                    old = previous.indices.contains(index) ? previous[index] : nil
                }
                return try transformJSON(item, local: old, headers: headers, replacing: replacing)
            }
        }
        return value
    }

    private static func transform<T: Codable>(_ value: T, local: T? = nil, replacing: Replace) throws -> T {
        let encoder = JSONEncoder()
        let object = try JSONSerialization.jsonObject(with: encoder.encode(value))
        let previous = try local.map { try JSONSerialization.jsonObject(with: encoder.encode($0)) }
        let transformed = try transformJSON(object, local: previous, replacing: replacing)
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: transformed))
    }

    private static func isScript(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("@js:") || text.hasPrefix("<js>")
    }

    public static func redactRules<T: Codable>(_ values: [T]) throws -> [T] {
        try transform(values, replacing: { _, _ in "" })
    }
}
