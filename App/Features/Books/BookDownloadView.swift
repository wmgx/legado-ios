import SwiftUI

struct BookDownloadView: View {
    let book: Book
    let chapters: [BookChapter]
    let source: BookSource
    let startIndex: Int
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    @State private var startError: String?
    @State private var isStarting = false
    @ObservedObject private var downloads = BookDownloadModel.shared
    @State private var wholeBook: Bool
    @State private var count = "50"

    private var readable: [BookChapter] { chapters.filter { !$0.isVolume } }
    private var cachedCount: Int { readable.filter { downloads.cachedURLs[book.bookUrl]?.contains($0.url) == true }.count }

    init(book: Book, chapters: [BookChapter], source: BookSource, startIndex: Int) {
        self.book = book
        self.chapters = chapters
        self.source = source
        self.startIndex = startIndex
        _wholeBook = State(initialValue: chapters.prefix(max(0, startIndex)).allSatisfy(\.isVolume))
    }

    var body: some View {
        let jobs = ChapterCachePlanner.plan(chapters: chapters, startIndex: wholeBook ? 0 : startIndex,
                                            limit: wholeBook ? nil : (Int(count) ?? 0))
        let downloaded = downloads.cachedURLs[book.bookUrl] ?? []
        let remaining = jobs.filter { !downloaded.contains($0.chapter.url) }
        let downloadedCount = jobs.count - remaining.count
        ReadingNavigationStack {
            Form {
                Section {
                    Text(book.name).font(.headline)
                    ReadingLabeledContent("已下载", value: "\(cachedCount) / \(readable.count) 章")
                }
                if let progress = downloads.progress[book.bookUrl] {
                    Section {
                        BookDownloadProgressView(bookURL: book.bookUrl)
                        if !progress.failures.isEmpty {
                            if let message = progress.failures.values.first {
                                Text(String(message.prefix(160))).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if downloads.progress[book.bookUrl]?.stage.continuesAutomatically != true {
                    Section {
                        Picker("范围", selection: $wholeBook) {
                            Text("整本书").tag(true)
                            Text("从当前章起").tag(false)
                        }.pickerStyle(.segmented)
                        if !wholeBook {
                            HStack {
                                Text("章节数")
                                TextField("50", text: $count).keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing).accessibilityIdentifier("download.chapterCount")
                                Text("章").foregroundStyle(.secondary)
                            }
                            HStack {
                                ForEach([10, 50, 100], id: \.self) { value in
                                    Button("\(value) 章") { count = String(value) }
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                }
                            }.buttonStyle(.borderless)
                        }
                        HStack(alignment: .top) {
                            Text("范围").font(.system(size: 17))
                            Spacer(minLength: 12)
                            VStack(alignment: .trailing, spacing: 2) {
                                if let first = jobs.first?.chapter, let last = jobs.last?.chapter {
                                    Text(first.title)
                                    Text("至 \(last.title)")
                                }
                                Text(downloadedCount > 0 ? "共 \(jobs.count) 章，其中已下载 \(downloadedCount) 章" : "共 \(jobs.count) 章")
                                    .font(.system(size: 13))
                            }
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        }
                        Button {
                            guard !isStarting, downloads.progress[book.bookUrl]?.stage.continuesAutomatically != true else { return }
                            startError = nil
                            isStarting = true
                            Task {
                                defer { isStarting = false }
                                if !library.contains(book) { await library.addOrUpdate(book) }
                                guard library.contains(book) else { startError = library.errorMessage ?? "无法保存到书架"; return }
                                guard downloads.progress[book.bookUrl]?.stage.continuesAutomatically != true else { return }
                                downloads.start(book: book, source: source, jobs: remaining)
                            }
                        } label: {
                            if isStarting { ProgressView() }
                            else { Text(remaining.isEmpty ? "已全部下载" : "下载 \(remaining.count) 章") }
                        }
                        .disabled(remaining.isEmpty || isStarting)
                        .accessibilityIdentifier("download.start")
                        ReadingInlineError(startError)
                    } header: { Text("下载范围") } footer: { Text("已下载章节可离线阅读，不会被自动清理。") }
                }
            }
            .navigationTitle("下载章节").navigationBarTitleDisplayMode(.inline)
            .readingScrollDismissesKeyboard()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
            }
        }
        .task { await downloads.refresh(book: book) }
    }
}

struct BookDownloadProgressView: View {
    let bookURL: String
    @ObservedObject private var downloads = BookDownloadModel.shared

    var body: some View {
        if let progress = downloads.progress[bookURL] {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(progress.title).font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(progress.succeeded.count) / \(progress.total)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityIdentifier("download.completed")
                }
                ProgressView(value: Double(progress.succeeded.count), total: Double(max(progress.total, 1)))
                    .tint(ReadingTheme.accent)
                HStack {
                    if progress.stage == .downloading { Button("暂停") { downloads.pause(bookURL) } }
                    else if progress.stage == .paused || progress.stage == .waiting { Button("继续下载") { downloads.resume(bookURL) } }
                    else if !progress.failures.isEmpty { Button("重试失败章节") { downloads.retryFailures(bookURL) } }
                    Spacer()
                    if !progress.failures.isEmpty { Text("失败 \(progress.failures.count) 章").foregroundStyle(.red) }
                }.font(.caption).buttonStyle(.borderless)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("章节下载")
            .accessibilityValue("\(progress.succeeded.count)/\(progress.total)")
            .accessibilityIdentifier("download.progress")
        }
    }
}

struct BookChapterStatusRow: View {
    let chapter: BookChapter
    let isCurrent: Bool
    let isRead: Bool
    let isDownloaded: Bool
    var compactDownloadStatus = false
    var displayTitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(displayTitle ?? chapter.title)
                    .font(isCurrent ? .subheadline.weight(.semibold) : .subheadline)
                    .foregroundStyle(Color.primary.opacity(isRead && !isCurrent ? 0.68 : 1)).lineLimit(2)
                if chapter.isVip {
                    Image(systemName: "lock").font(.caption).foregroundStyle(.secondary).accessibilityLabel("付费章节")
                }
            }
            HStack {
                let status = isCurrent ? "正在阅读" : (isRead ? "已读" : "未读")
                Text(chapter.statusText(status)).lineLimit(1).truncationMode(.tail)
                Spacer()
                if compactDownloadStatus {
                    if isDownloaded {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 13))
                            Text("已下载").font(.system(size: 12)).fixedSize()
                        }
                        .foregroundStyle(.secondary)
                    }
                } else {
                    Label(isDownloaded ? "已下载" : "可下载", systemImage: isDownloaded ? "checkmark.circle" : "arrow.down.circle").fixedSize()
                }
            }.font(.caption2).foregroundStyle(Color.primary.opacity(0.68))
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(ReadingTheme.separator).frame(height: 0.5) }
        .contentShape(Rectangle())
    }
}

struct ShelfDownloadStatus: View {
    let book: Book
    let grid: Bool
    private struct Status: Equatable {
        let paused: Bool
        let completed: Int
        let total: Int

        init?(_ record: BookDownloadRecord?) {
            guard let record, record.stage != .finished else { return nil }
            paused = record.stage == .paused
            completed = record.succeeded.count
            total = record.total
        }
    }

    @State private var status: Status?

    var body: some View {
        Group {
            if let status {
                if grid {
                    ZStack {
                        Circle().fill(ReadingTheme.canvas.opacity(0.92))
                        Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2.5).frame(width: 16, height: 16)
                        Circle().trim(from: 0, to: CGFloat(status.completed) / CGFloat(max(status.total, 1)))
                            .stroke(ReadingTheme.accent, lineWidth: 2.5).rotationEffect(.degrees(-90)).frame(width: 16, height: 16)
                        Image(systemName: status.paused ? "pause.fill" : "arrow.down")
                            .font(.system(size: status.paused ? 7 : 8, weight: status.paused ? .regular : .bold))
                            .foregroundStyle(.primary)
                    }.frame(width: 22, height: 22).transition(.opacity)
                } else {
                    Text("\(status.paused ? "已暂停" : "下载") \(status.completed)/\(status.total)")
                        .font(.caption.monospacedDigit()).foregroundStyle(status.paused ? Color.secondary : ReadingTheme.accent)
                }
            } else if !grid {
                Text(BookReadingPresentation.progressLabel(book))
            }
        }.onReceive(BookDownloadModel.shared.$progress.map { Status($0[book.bookUrl]) }
            .removeDuplicates().throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)) { next in
                withAnimation(grid && next == nil ? .easeOut(duration: 0.2) : nil) { status = next }
            }
    }
}
