import Foundation
import Testing
import ZIPFoundation
@testable import LegadoCore

struct ReadingBackupTests {
    @Test func roundTripKeepsFartherProgress() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("backup.zip")
        var backup = ReadingBackup()
        var book = Book(bookUrl: "https://example.invalid/book", name: "测试书", origin: "https://example.invalid")
        book.durChapterIndex = 2
        let source = BookSource(bookSourceUrl: "https://example.invalid", bookSourceName: "测试书源")
        let bookmark = Bookmark(time: 42, bookName: book.name)
        try backup.set([book], at: "bookshelf.json")
        try backup.set([source], at: "bookSource.json")
        try backup.set([bookmark], at: "bookmark.json")
        let setting = try PropertyListSerialization.data(fromPropertyList: ["value": 1], format: .binary, options: 0)
        try backup.set(["pageAnim": setting], at: "legado-ios/settings.json")
        backup.manifest = .init(appVersion: "1", includesSecrets: false, contents: ["书架": 1], redactedSpeechIDs: [])
        let localBook = folder.appendingPathComponent("测试.txt")
        try Data("本地书文件".utf8).write(to: localBook)
        let path = BackupCategory.local.filePrefix + localBook.lastPathComponent
        backup.files[path] = localBook
        try backup.write(to: url)
        let restored = try ReadingBackup.read(from: url, extractingTo: folder)
        var local = book
        local.durChapterIndex = 3
        let decoded = try restored.get([Book].self, at: "bookshelf.json")
        let incoming = try #require(decoded)
        #expect(ReadingBackup.merge(incoming, into: [local], choose: ReadingBackup.fartherBook) == [local])
        #expect(ReadingBackup.merge(incoming, into: [local], overwrite: true, choose: ReadingBackup.fartherBook) == [book])
        var fartherEPUB = book
        fartherEPUB.readConfig = BookReadConfig()
        fartherEPUB.readConfig?.epubLocation = #"{"locations":{"progression":0.8}}"#
        var earlierEPUB = fartherEPUB
        earlierEPUB.durChapterTime += 1
        earlierEPUB.readConfig?.epubLocation = #"{"locations":{"progression":0.2}}"#
        #expect(ReadingBackup.fartherBook(fartherEPUB, earlierEPUB) == fartherEPUB)
        #expect(try restored.get([BookSource].self, at: "bookSource.json") == [source])
        #expect(try restored.get([Bookmark].self, at: "bookmark.json") == [bookmark])
        #expect(try restored.get([String: Data].self, at: "legado-ios/settings.json") == ["pageAnim": setting])
        #expect(restored.manifest?.format == 1)
        let restoredFile = try #require(restored.files[path])
        #expect(try Data(contentsOf: restoredFile) == Data("本地书文件".utf8))
    }

    @Test func readsAndroidFilesAndCountsUnsupportedPreferences() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("android.zip")
        let archive = try Archive(url: url, accessMode: .create)
        for (path, text) in [
            "bookSource.json": #"[{"bookSourceUrl":"https://example.invalid","bookSourceName":"测试源"}]"#,
            "bookshelf.json": #"[{"bookUrl":"https://example.invalid/book","origin":"https://example.invalid","name":"测试书","durChapterIndex":5}]"#,
            "replaceRule.json": #"[{"id":42,"name":"净化","pattern":"广告","order":3}]"#,
            "config.xml": #"<map><boolean name="androidOnly" value="true"/><boolean name="enableReadRecord" value="false"/></map>"#
        ] {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        let backup = try ReadingBackup.read(from: url, extractingTo: folder)
        #expect(backup.manifest == nil)
        #expect(try backup.get([Book].self, at: "bookshelf.json")?.first?.durChapterIndex == 5)
        #expect(try backup.get([BookSource].self, at: "bookSource.json")?.first?.bookSourceName == "测试源")
        #expect(try backup.get([ReplaceRule].self, at: "replaceRule.json")?.first?.sortOrder == 3)
        #expect(backup.skipped == ["config.xml / androidOnly"])
        #expect(backup.count(.settings) == 1)
    }

    @Test func secretFreeSpeechExportBlanksKnownValuesAndPreservesScripts() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("speech.zip")
        var engine = HttpTTS(id: 42, name: "引擎", url: #"https://example.invalid/tts?voice={{ "a&b#c" }}&%61piKey=url-value,{"body":"{\"token\":\"body-value\"}","headers":{"Ocp-Apim-Subscription-Key":"request-value"}}"#)
        engine.header = #"{Authorization:'header-value','Content-Type':'application/json',Cookie:'cookie-value'}"#
        engine.loginUi = #"[{"name":"apiKey","default":"form-value"}]"#
        engine.jsLib = #"function getToken() { return "preserved"; }"#
        var backup = ReadingBackup()
        try backup.set([BackupPrivacy.redact(engine)], at: "httpTTS.json")
        try backup.write(to: url)
        let restored = try ReadingBackup.read(from: url, extractingTo: folder)
        let data = try #require(restored.documents["httpTTS.json"])
        let json = String(decoding: data, as: UTF8.self)
        for value in ["url-value", "body-value", "request-value", "header-value", "form-value", "cookie-value"] {
            #expect(!json.contains(value))
        }
        let clean = try restored.get([HttpTTS].self, at: "httpTTS.json")?.first
        #expect(clean?.url.contains("voice={{ \"a&b#c\" }}&%61piKey=") == true)
        #expect(clean?.jsLib == engine.jsLib)
        #expect(restored.documents[ReadingBackup.cookiePath] == nil)
        #expect(restored.documents[ReadingBackup.loginPath] == nil)
    }

    @Test func redactedBackupMergePreservesLocalCredentials() throws {
        var engine = HttpTTS(id: 42, name: "本机引擎", url: #"https://example.invalid/tts?voice=1&apiKey=test-key-123,{"body":"{\"secret\":\"test-key-123\",\"voice\":1}"}"#)
        engine.header = #"{Authorization:'test-key-123'}"#
        let redacted = try BackupPrivacy.redact(engine)
        let unchanged = try BackupPrivacy.mergeRedacted(redacted, with: engine)
        #expect(unchanged == engine)

        var edited = redacted
        edited.name = "备份引擎"
        edited.url = edited.url.replacingOccurrences(of: "voice=1", with: "voice=2")
        edited.header = #"{"Content-Type":"application/json","authorization":""}"#
        let restored = try BackupPrivacy.mergeRedacted(edited, with: engine)
        #expect(restored.name == edited.name)
        #expect(restored.url.contains("voice=2&apiKey=test-key-123"))
        #expect(restored.url.components(separatedBy: "test-key-123").count == 3)
        #expect(restored.header?.contains("test-key-123") == true)
        let redactedAgain = try BackupPrivacy.redact(restored)
        #expect(redactedAgain.url == edited.url)
        #expect(redactedAgain.header?.contains(#""authorization":"""#) == true)
        #expect(redactedAgain.header?.contains("application/json") == true)

        var source = BookSource(bookSourceUrl: "https://example.invalid", bookSourceName: "书源")
        source.searchUrl = "https://example.invalid/search?token=test-key-123"
        var rss = RssSource()
        rss.sourceUrl = source.bookSourceUrl
        rss.header = engine.header
        let strippedSource = try BackupPrivacy.redactRules([source])[0]
        let strippedRSS = try BackupPrivacy.redactRules([rss])[0]
        #expect(try BackupPrivacy.mergeRedacted(strippedSource, with: source) == source)
        #expect(try BackupPrivacy.mergeRedacted(strippedRSS, with: rss) == rss)
        #expect(try !BackupPrivacy.hasCredentials(redacted, loginInfo: #"{"voice":"default","apiKey":null}"#))
        #expect(try BackupPrivacy.hasCredentials(redacted, loginInfo: #"{"apiKey":"test-key-123"}"#))
        #expect(try BackupPrivacy.hasCredentials(restored))
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
