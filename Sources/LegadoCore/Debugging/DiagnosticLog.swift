import Foundation

public struct DiagnosticLogEntry: Codable, Identifiable, Sendable {
    public enum Level: String, Codable, CaseIterable, Sendable { case info, warning, error }
    public var id: UUID
    public var date: Date
    public var level: Level
    public var category: String
    public var message: String
}

public final class DiagnosticLog: @unchecked Sendable {
    public static let shared = DiagnosticLog()
    private let queue = DispatchQueue(label: "Legado.DiagnosticLog", qos: .utility)
    private let fileURL: URL
    private let maximumEntries: Int
    private let isEnabled: @Sendable () -> Bool
    private var entries: [DiagnosticLogEntry]?
    private var privateBookNames: [String] = []
    private var dirty = false
    private var flushScheduled = false

    public init(directory: URL? = nil, maximumEntries: Int = 500,
                isEnabled: @escaping @Sendable () -> Bool = { ApplicationSettingsStore.shared.settings.recordLog }) {
        fileURL = (directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Legado/Logs", isDirectory: true)).appendingPathComponent("diagnostics.json")
        self.maximumEntries = max(1, maximumEntries)
        self.isEnabled = isEnabled
    }

    public func setPrivateBookNames(_ names: [String]) {
        let names = Set(names.filter { !$0.isEmpty }.flatMap { name in
            [name, name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name]
        }).sorted { $0.count > $1.count }
        queue.async { [self] in
            guard names != privateBookNames else { return }
            privateBookNames = names
            loadIfNeeded()
            for index in entries?.indices ?? 0..<0 {
                guard let entry = entries?[index] else { continue }
                let message = redactBookNames(entry.message)
                if message != entry.message {
                    entries?[index].message = message
                    dirty = true
                }
            }
            if dirty { scheduleFlush() }
        }
    }

    private func redactBookNames(_ value: String) -> String {
        privateBookNames.reduce(value) { message, name in
            message.replacingOccurrences(of: name, with: Book.privateDisplayName, options: .caseInsensitive)
        }
    }

    public func record(_ level: DiagnosticLogEntry.Level = .info, category: String, message: String, preserveFullMessage: Bool = false) {
        guard isEnabled() else { return }
        let timestamp = Date()
        queue.async { [self] in
            loadIfNeeded()
            let message = redactBookNames(message)
            entries?.append(.init(id: UUID(), date: timestamp, level: level,
                                  category: String(category.prefix(80)),
                                  message: Self.redact(preserveFullMessage ? message : String(message.prefix(2048)))))
            if let count = entries?.count, count > maximumEntries {
                entries?.removeFirst(count - maximumEntries)
            }
            dirty = true
            scheduleFlush()
        }
    }

    public func snapshot() -> [DiagnosticLogEntry] {
        queue.sync {
            loadIfNeeded()
            return Array((entries ?? []).reversed())
        }
    }

    public func clear() throws {
        try queue.sync {
            if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
            entries = []
            dirty = false
        }
    }

    public func flush() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                continuation.resume(with: Result { try persistIfDirty() })
            }
        }
    }

    private func loadIfNeeded() {
        guard entries == nil else { return }
        let stored = (try? JSONDecoder().decode([DiagnosticLogEntry].self, from: Data(contentsOf: fileURL))) ?? []
        entries = Array(stored.suffix(maximumEntries))
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(500)) { [self] in
            flushScheduled = false
            try? persistIfDirty()
        }
    }

    public func export() -> String {
        let formatter = ISO8601DateFormatter()
        return snapshot().reversed().map {
            "\(formatter.string(from: $0.date)) [\($0.level.rawValue.uppercased())] [\($0.category)] \($0.message)"
        }.joined(separator: "\n")
    }

    public func network(_ request: URLRequest, status: Int? = nil, error: Error? = nil, startedAt: Date) {
        // URL query strings, credentials and fragments can contain access tokens.
        let url = request.url.map(Self.safeURL) ?? "未知地址"
        let duration = Int(Date().timeIntervalSince(startedAt) * 1000)
        let result: String
        if let error, case HTTPClientError.statusResponse(let response) = error {
            result = "HTTP \(response.statusCode)"
        } else {
            result = error.map { "失败 (\(($0 as NSError).domain):\(($0 as NSError).code))" } ?? "HTTP \(status ?? 0)"
        }
        record(error != nil || (status ?? 0) >= 400 ? .error : .info, category: "网络",
               message: "\(request.httpMethod ?? "GET") \(url) · \(result) · \(duration) ms")
    }

    public static func safeURL(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "[URL]" }
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        return parts.string ?? "[URL]"
    }

    public static func redact(_ text: String) -> String {
        var value = text
        if let regex = try? NSRegularExpression(pattern: #"https?://[^\s\"<>]+"#) {
            for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                guard let range = Range(match.range, in: value), let url = URL(string: String(value[range])) else { continue }
                value.replaceSubrange(range, with: safeURL(url))
            }
        }
        for pattern in [
            #"(?im)(authorization|cookie)["']?(\s*[=:]\s*)[^\r\n]+"#,
            #"(?i)["']?(password|passwd|token|secret)["']?(\s*[=:]\s*)(?:"[^"]*"|'[^']*'|[^\s,;]+)"#
        ] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                value = regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "$1$2[已隐藏]")
            }
        }
        return value
    }

    private func persistIfDirty() throws {
        guard dirty, let entries else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        dirty = false
    }
}
