import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct DiagnosticLogView: View {
    @ScaledMetric(relativeTo: .footnote) private var logRowHeight = 84.0
    @State private var rows: [LogRow] = []
    @State private var visibleRows: [LogRow] = []
    @State private var query = ""
    @State private var level = "all"
    @State private var isLoading = true
    @State private var loadVersion = 0
    @State private var rowVersion = 0
    @State private var confirmsClear = false
    @State private var exportsLog = false
    @State private var exportText = ""

    private struct LogRow: Identifiable, Sendable {
        let entry: DiagnosticLogEntry
        let summary: String
        let levelTitle: String
        let dateTitle: String
        var id: UUID { entry.id }

        init(_ entry: DiagnosticLogEntry) {
            self.entry = entry
            summary = String(entry.message.prefix(300))
            levelTitle = switch entry.level { case .info: "信息"; case .warning: "警告"; case .error: "错误" }
            dateTitle = entry.date.formatted(.dateTime.month().day().hour().minute().second())
        }
    }

    private struct Filter: Equatable {
        let query: String
        let level: String
        let version: Int
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("正在加载日志")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ReadingTheme.canvas)
            } else {
                logList
            }
        }
        .navigationTitle("日志与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private var logList: some View {
        let filter = Filter(query: query.trimmingCharacters(in: .whitespacesAndNewlines), level: level, version: rowVersion)
        return List {
            Section {
                Picker("级别", selection: $level) {
                    Text("全部").tag("all")
                    Text("信息").tag("info")
                    Text("警告").tag("warning")
                    Text("错误").tag("error")
                }.pickerStyle(.segmented)
                Text("\(rows.count) 条日志 · 下拉刷新")
                    .font(.footnote).foregroundStyle(.secondary)
            } footer: {
                Text("开启记录后会保存网络请求、JS 输出和运行错误。iOS 会延迟提供崩溃报告，可搜索「系统诊断」。")
            }
            if visibleRows.isEmpty {
                ReadingUnavailableView(query.isEmpty ? "暂无日志" : "没有匹配的日志", systemImage: "doc.text.magnifyingglass")
            } else {
                ForEach(visibleRows) { row in
                    NavigationLink {
                        DiagnosticLogDetail(entry: row.entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(row.entry.category).font(.caption.weight(.semibold))
                                Text(row.levelTitle).font(.caption)
                                    .foregroundStyle(row.entry.level == .error ? .red : .secondary)
                                Spacer()
                                Text(row.dateTitle)
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(row.summary).font(.system(.footnote, design: .monospaced)).lineLimit(3)
                        }.frame(height: logRowHeight, alignment: .topLeading)
                    }
                }
            }
        }
        .readingSearchable(text: $query, prompt: "搜索内容或分类")
        .task(id: filter) { await applyFilter(filter) }
        .refreshable { await reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("日志操作", systemImage: "ellipsis") {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
                    Button("导出全部日志", systemImage: "square.and.arrow.up") {
                        Task {
                            exportText = await Task.detached(priority: .userInitiated) { DiagnosticLog.shared.export() }.value
                            exportsLog = true
                        }
                    }.disabled(rows.isEmpty)
                    Button("清空日志", systemImage: "trash", role: .destructive) { confirmsClear = true }
                        .disabled(rows.isEmpty)
                }
            }
        }
        .confirmationDialog("清空全部日志？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("清空日志", role: .destructive) {
                Task {
                    do {
                        try await Task.detached { try DiagnosticLog.shared.clear() }.value
                        await reload()
                        Toast.show("日志已清空")
                    } catch {
                        reportFailure("清空日志失败", error)
                    }
                }
            }
        }
        .fileExporter(isPresented: $exportsLog, document: DiagnosticLogDocument(text: exportText),
                      contentType: .plainText, defaultFilename: "阅读诊断日志") { result in
            if case .failure(let error) = result { reportFailure("日志导出失败", error) }
        }
    }

    private func reload() async {
        loadVersion &+= 1
        let generation = loadVersion
        let next = await Task.detached(priority: .userInitiated) {
            DiagnosticLog.shared.snapshot().map(LogRow.init)
        }.value
        guard !Task.isCancelled, generation == loadVersion else { return }
        rows = next
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, level == "all" {
            visibleRows = next
        }
        rowVersion &+= 1
        isLoading = false
    }

    private func applyFilter(_ filter: Filter) async {
        if filter.query.isEmpty, filter.level == "all" {
            visibleRows = rows
            return
        }
        if !filter.query.isEmpty {
            do { try await Task.sleep(nanoseconds: 250_000_000) }
            catch { return }
        }
        let source = rows
        let task = Task.detached(priority: .userInitiated) {
            source.filter { row in
                guard !Task.isCancelled,
                      filter.level == "all" || row.entry.level.rawValue == filter.level else { return false }
                return filter.query.isEmpty ||
                    row.entry.category.localizedCaseInsensitiveContains(filter.query) ||
                    row.entry.message.localizedCaseInsensitiveContains(filter.query)
            }
        }
        let filtered = await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
        guard !Task.isCancelled, rowVersion == filter.version,
              filter.level == level, filter.query == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        visibleRows = filtered
    }

    private func reportFailure(_ message: String, _ error: Error) {
        Toast.reportFailure(message, category: "诊断日志", subject: "诊断日志", reason: error.localizedDescription)
    }
}

private struct DiagnosticLogDetail: View {
    let entry: DiagnosticLogEntry

    var body: some View {
        Group {
            if entry.message.utf8.count > 8_192 {
                LongDiagnosticText(message: entry.message)
            } else {
                ScrollView {
                    Text(entry.message).font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
        .navigationTitle(entry.category)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("复制") {
                    UIPasteboard.general.string = entry.message
                    Toast.show("已复制日志")
                }
            }
        }
    }
}

private struct LongDiagnosticText: UIViewRepresentable {
    let message: String

    func makeUIView(context: Context) -> UITextView {
        let view: UITextView
        if #available(iOS 16, *) { view = UITextView(usingTextLayoutManager: true) }
        else { view = UITextView() }
        view.isEditable = false
        view.isSelectable = true
        view.text = message
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textColor = .label
        view.backgroundColor = .systemBackground
        view.textContainerInset = .init(top: 16, left: 12, bottom: 16, right: 12)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}
}

private struct DiagnosticLogDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents: Data(text.utf8)) }
}
