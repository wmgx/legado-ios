import Foundation

public actor SourceQuality {
    public enum Kind: String, Sendable { case search, directory, content }

    public struct Requests: Codable, Sendable {
        var successes = 0
        var failures = 0
        var milliseconds: [Int] = []
    }

    public struct Statistics: Codable, Sendable {
        var requests: [String: Requests] = [:]
        var recentSuccesses: [Bool] = []
        var recentMilliseconds: [Int] = []

        mutating func record(_ kind: Kind, success: Bool, milliseconds: Int) {
            var request = requests[kind.rawValue, default: Requests()]
            if success { request.successes += 1 } else { request.failures += 1 }
            request.milliseconds = Array((request.milliseconds + [milliseconds]).suffix(20))
            requests[kind.rawValue] = request
            recentSuccesses = Array((recentSuccesses + [success]).suffix(50))
            recentMilliseconds = Array((recentMilliseconds + [milliseconds]).suffix(20))
        }

        public var score: Int? {
            guard recentSuccesses.count >= 3, !recentMilliseconds.isEmpty else { return nil }
            let durations = recentMilliseconds.sorted()
            let middle = durations.count / 2
            let median = (Double(durations[middle]) + Double(durations[(durations.count - 1) / 2])) / 2
            let rate = Double(recentSuccesses.filter { $0 }.count) / Double(recentSuccesses.count)
            return Int((70 * rate + 30 * min(1, max(0, (5_000 - median) / 4_500))).rounded())
        }
    }

    public static let shared = SourceQuality(
        file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sources/stats.json")
    )
    static var live: SourceQuality? {
        #if SWIFT_PACKAGE
        nil
        #else
        shared
        #endif
    }

    private let file: URL
    private var sources: [String: Statistics]?
    private var pendingSave: Task<Void, Never>?

    public init(file: URL) { self.file = file }

    public func scores() -> [String: Int] {
        load()
        return sources?.compactMapValues(\.score) ?? [:]
    }

    public static func rank(_ score: Int?) -> Int { score.map { $0 * 2 } ?? 119 }

    public func record(_ source: String, _ kind: Kind, success: Bool, since start: TimeInterval) {
        guard !Task.isCancelled else { return }
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        load()
        sources?[source, default: Statistics()].record(kind, success: success, milliseconds: milliseconds)
        guard pendingSave == nil else { return }
        pendingSave = Task {
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            flush()
        }
    }

    public func flush() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var excludedDirectory = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try excludedDirectory.setResourceValues(values)
            try JSONEncoder().encode(sources).write(to: file, options: .atomic)
        } catch {
            DiagnosticLog.shared.record(.warning, category: "书源质量", message: error.localizedDescription)
        }
    }

    private func load() {
        guard sources == nil else { return }
        do {
            sources = try JSONDecoder().decode([String: Statistics].self, from: Data(contentsOf: file))
        } catch {
            sources = [:]
            if FileManager.default.fileExists(atPath: file.path) {
                DiagnosticLog.shared.record(.warning, category: "书源质量", message: error.localizedDescription)
            }
        }
    }
}
