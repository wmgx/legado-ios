import Foundation
#if SWIFT_PACKAGE
import LegadoCore
#endif

struct SourceCheckResult: Codable, Equatable, Sendable {
    let reason: String?
    let milliseconds: Int
    let checkedAt: Date
    var available: Bool { reason == nil }

    static func check(_ source: BookSource, using service: BookSearchService) async -> Self? {
        let started = ProcessInfo.processInfo.systemUptime
        let (results, continuation) = AsyncStream<Self>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let search = Task {
            let outcome = await service.search(keyword: "斗罗大陆", page: 1, source: source, timeoutLimit: 15, recordsQuality: false)
            guard !Task.isCancelled else { return }
            let error = outcome.diagnostics.first { $0.severity == .error }
            let reason = error?.message ?? (outcome.books.isEmpty ? "没有搜索结果" : nil)
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            continuation.yield(Self(reason: elapsed >= 15_000 ? "检测超时" : reason,
                                    milliseconds: min(elapsed, 15_000), checkedAt: Date()))
            continuation.finish()
        }
        let timer = Task {
            do { try await Task.sleep(nanoseconds: 15_000_000_000) }
            catch { return }
            continuation.yield(Self(reason: "检测超时", milliseconds: 15_000, checkedAt: Date()))
            continuation.finish()
        }
        // shortcut: 已进入同步 JS 的工作只能等其退出，底层支持中断后可直接用结构化竞速。
        defer { search.cancel(); timer.cancel() }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else { return nil }
        #if !SWIFT_PACKAGE
        await SourceQuality.shared.record(source.id, .search, success: result.available, since: started)
        #endif
        return result
    }
}

func duplicateSourceNumbers(_ sources: [BookSource]) -> [String: Int] {
    let groups = Dictionary(grouping: sources) {
        $0.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    var numbers: [String: Int] = [:]
    for group in groups.values where group.count > 1 {
        for (index, source) in group.enumerated() { numbers[source.id] = index + 1 }
    }
    return numbers
}

func sourceHost(_ address: String) -> String {
    guard let host = URL(string: address)?.host, !host.isEmpty else { return address }
    return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
}

extension BookSource {
    var listSubtitle: String { ([sourceHost(bookSourceUrl)] + groups).joined(separator: " · ") }
}

extension SourceLibraryModel {
    var failedCheckIDs: Set<String> {
        checkedIDs.filter { checkResults[$0]?.available == false }
    }

    func startCheck(sourceIDs: Set<String>? = nil, service: BookSearchService) {
        guard checkTask == nil else { return }
        let selected = sources.filter { $0.enabled && (sourceIDs?.contains($0.id) ?? true) }
        guard !selected.isEmpty else { return }
        checkTotal = selected.count
        checkedIDs = []
        checkedCount = 0
        showCheckSummary = true
        checkTask = Task {
            var recovered = Set<String>()
            await withTaskGroup(of: (BookSource, SourceCheckResult?).self) { group in
                var remaining = selected.makeIterator()
                func enqueue() {
                    guard !Task.isCancelled, let source = remaining.next() else { return }
                    group.addTask { (source, await SourceCheckResult.check(source, using: service)) }
                }
                for _ in 0..<8 { enqueue() }
                while let (source, result) = await group.next(), !Task.isCancelled {
                    checkedCount += 1
                    if let result, sources.contains(source), !invalidatedChecks.contains(source.id) {
                        checkResults[source.id] = result
                        checkedIDs.insert(source.id)
                        if result.available && source.hasGroup("失效") { recovered.insert(source.id) }
                    }
                    if checkedCount.isMultiple(of: 16) { saveChecks() }
                    enqueue()
                }
            }
            let currentRecovered = recovered.intersection(checkedIDs)
            if !currentRecovered.isEmpty { await removeGroup("失效", from: currentRecovered, announce: false) }
            saveChecks()
            invalidatedChecks.removeAll()
            checkTask = nil
        }
    }

    func clearChecks(_ ids: Set<String>) {
        if checkTask != nil { invalidatedChecks.formUnion(ids) }
        checkedIDs.subtract(ids)
        var changed = false
        for id in ids where checkResults[id] != nil {
            checkResults.removeValue(forKey: id)
            changed = true
        }
        if changed { saveChecks() }
    }

    func saveChecks() {
        guard let checkFile else { return }
        do {
            var directory = checkFile.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var settings = URLResourceValues()
                settings.isExcludedFromBackup = true
                try directory.setResourceValues(settings)
            }
            try JSONEncoder().encode(checkResults).write(to: checkFile, options: .atomic)
        } catch {
            notice = .init(kind: .error, title: "无法保存检测结果", detail: error.localizedDescription)
        }
    }
}
