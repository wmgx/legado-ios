import SwiftUI

@MainActor
private final class CacheManagementModel: ObservableObject {
    @Published private(set) var entries = 0
    @Published private(set) var bytes = 0
    @Published private(set) var downloadedEntries = 0
    @Published private(set) var downloadedBytes = 0
    @Published private(set) var isWorking = false
    @Published var loadFailed = false
    private let cache = BookDownloadModel.shared.cache

    func load() async {
        do {
            let statistics = try await cache.statistics()
            let downloaded = try await cache.downloadedStatistics()
            entries = statistics.entries
            bytes = statistics.bytes
            downloadedEntries = downloaded.entries
            downloadedBytes = downloaded.bytes
            loadFailed = false
        } catch {
            loadFailed = true
            DiagnosticLog.shared.record(.warning, category: "存储", message: "缓存统计：\(error.localizedDescription)")
        }
    }

    func clear(temporaryOnly: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            if temporaryOnly {
                try await cache.removeTemporaryCache()
            } else {
                BookDownloadModel.shared.reset()
                try await cache.removeAll()
            }
            await load()
            Toast.show("缓存已清理")
        } catch {
            Toast.reportFailure("清理缓存失败", category: "存储", subject: "阅读缓存", reason: error.localizedDescription)
        }
    }
}

struct CacheManagementView: View {
    @StateObject private var model = CacheManagementModel()
    @State private var confirmsClear = false
    @State private var temporaryOnly = true
    @State private var settingsError: String?
    @State private var settings = ApplicationSettingsStore.shared.settings

    var body: some View {
        List {
            if model.loadFailed {
                ReadingLoadError(title: "存储统计读取失败") { Task { await model.load() } }
            }
            Section("阅读缓存") {
                Picker("容量上限", selection: cacheSetting(\.chapterCacheMB)) {
                    ForEach([16, 32, 64, 128, 256, 512, 1024, 2048, 4096], id: \.self) {
                        Text($0 >= 1024 ? "\($0 / 1024) GB" : "\($0) MB").tag($0)
                    }
                }
                Stepper(settings.prefetchChapters == 0 ? "关闭章节预加载" : "预加载 \(settings.prefetchChapters) 章", value: cacheSetting(\.prefetchChapters), in: 0...20)
                ReadingInlineError(settingsError)
                Text("默认提前缓存后续 10 章，翻章或滚动进入下一章时继续补齐；已缓存章节不重复下载。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("修改后立即生效。超限后清理临时缓存，不影响主动下载的章节。")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                ReadingLabeledContent("已下载", value: "\(model.downloadedEntries) 章")
                ReadingLabeledContent("占用空间", value: size(model.downloadedBytes))
            } header: { Text("离线下载") } footer: { Text("主动下载的章节不会被自动清理。") }
            Section {
                ReadingLabeledContent("已缓存", value: "\(max(model.entries - model.downloadedEntries, 0)) 章")
                ReadingLabeledContent("占用空间", value: size(max(model.bytes - model.downloadedBytes, 0)))
            } header: { Text("阅读缓存") } footer: { Text("阅读与预加载产生的临时正文，超出容量后自动清理。") }
            Section {
                NavigationLink("存储维护") { StorageMaintenanceView() }
            }
            Section {
                Button("仅清理临时缓存") { temporaryOnly = true; confirmsClear = true }
                    .disabled(model.entries <= model.downloadedEntries || model.isWorking)
                Button("清空下载和缓存", role: .destructive) { temporaryOnly = false; confirmsClear = true }
                    .disabled(model.entries == 0 || model.isWorking)
            } footer: {
                Text("仅清理临时缓存会保留主动下载的章节，继续阅读时会按需重新缓存。")
            }

        }
        .navigationTitle("存储空间")
        .confirmationDialog(temporaryOnly ? "仅清理临时缓存？" : "清空下载和缓存？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(temporaryOnly ? "清理临时缓存" : "清空", role: .destructive) {
                Task { await model.clear(temporaryOnly: temporaryOnly) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(temporaryOnly ? "已下载章节、本地文件和阅读进度会保留。" : "离线下载也会被删除，网络正文需要重新下载。本地文件与阅读进度会保留。")
        }
        .task { await model.load() }
        .overlay { if model.isWorking { ProgressView() } }
    }

    private func cacheSetting(_ keyPath: WritableKeyPath<ApplicationSettings, Int>) -> Binding<Int> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in
            var updated = ApplicationSettingsStore.shared.settings
            updated[keyPath: keyPath] = value
            do {
                try ApplicationSettingsStore.shared.save(updated)
                settings = updated
                settingsError = nil
                Task {
                    do { try await ChapterContentCache.live().pruneIfNeeded(); await model.load() }
                    catch { Toast.reportFailure("缓存整理失败", category: "存储", subject: "阅读缓存", reason: error.localizedDescription) }
                }
            } catch { settingsError = error.localizedDescription }
        })
    }

    private func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
}
