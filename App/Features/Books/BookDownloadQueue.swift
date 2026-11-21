import Foundation
import OSLog
#if SWIFT_PACKAGE
import LegadoCore
#endif

struct BookDownloadRecord: Codable, Equatable {
    enum Stage: String, Codable {
        case downloading, waiting, paused, finished

        var continuesAutomatically: Bool { self == .downloading || self == .waiting }
    }

    struct Job: Codable, Equatable {
        let chapter: BookChapter
        let nextChapterURL: String?
    }

    let bookURL: String
    let name: String
    let sourceID: String
    let jobs: [Job]
    var succeeded = Set<String>()
    var failures: [String: String] = [:]
    var stage: Stage = .downloading
    var createdAt = Date()
    var updatedAt = Date()

    var total: Int { jobs.count }
    var title: String {
        switch stage {
        case .downloading: "正在下载"
        case .waiting: "等待继续"
        case .paused: "已暂停"
        case .finished:
            if failures.isEmpty { "下载完成" }
            else if succeeded.isEmpty { "下载失败" }
            else { "部分完成" }
        }
    }
}

struct BookDownloadQueue {
    static let logger = Logger(subsystem: "com.epiboly.legado", category: "chapter-download")
    static let live = Self(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("downloads/queue.json"))
    let url: URL

    func load() -> [BookDownloadRecord] {
        do {
            return try JSONDecoder().decode([BookDownloadRecord].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            Self.logger.error("Could not read download queue: \(error.localizedDescription)")
            return []
        }
    }

    func save(_ records: [BookDownloadRecord]) {
        do {
            if records.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(records).write(to: url, options: .atomic)
            }
        } catch {
            Self.logger.error("Could not write download queue: \(error.localizedDescription)")
        }
    }
}
