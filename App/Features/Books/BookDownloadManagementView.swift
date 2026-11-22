import SwiftUI

struct BookDownloadManagementView: View {
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sources: SourceLibraryModel
    @ObservedObject private var downloads = BookDownloadModel.shared
    @State private var deleting: BookDownloadRecord?

    var body: some View {
        let records = downloads.progress.values.sorted { $0.createdAt > $1.createdAt }
        let active = records.filter { $0.stage.continuesAutomatically }
        let paused = records.filter { $0.stage == .paused }
        let finished = records.filter { $0.stage == .finished }
        List {
            section("正在下载", records: active)
            section("已暂停", records: paused)
            section("已完成", records: finished)
        }
        .listStyle(.insetGrouped)
        .overlay {
            if records.isEmpty {
                ReadingUnavailableView("没有下载任务", systemImage: "arrow.down.circle")
            }
        }
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("全部暂停", action: downloads.pauseAll).disabled(active.isEmpty)
                    Button("全部继续", action: downloads.resumeAll)
                        .disabled(paused.isEmpty && !active.contains { $0.stage == .waiting })
                    Button("清除已完成", role: .destructive, action: downloads.clearFinished).disabled(finished.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("下载操作")
            }
        }
        .alert("删除任务", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { record in
            Button("删除任务", role: .destructive) { downloads.remove(record.bookURL) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("已下载的章节会保留")
        }
    }

    @ViewBuilder
    private func section(_ title: String, records: [BookDownloadRecord]) -> some View {
        if !records.isEmpty {
            Section(title) {
                ForEach(records, id: \.bookURL) { record in
                    row(record)
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { deleting = record } label: {
                                Label("删除任务", systemImage: "trash")
                            }
                            if !record.failures.isEmpty {
                                Button { downloads.retryFailures(record.bookURL) } label: {
                                    Label("重试失败", systemImage: "arrow.clockwise")
                                }
                                .tint(ReadingTheme.accent)
                            }
                        }
                }
            }
        }
    }

    private func row(_ record: BookDownloadRecord) -> some View {
        let book = library.books.first { $0.bookUrl == record.bookURL }
        let isPrivate = book?.isPrivate == true
        let name = isPrivate ? Book.privateDisplayName : record.name
        let source = sources.sources.first { $0.id == book?.origin && $0.enabled }
        let succeeded = record.succeeded.count
        let resume = record.stage == .paused || record.stage == .waiting
        return HStack(spacing: 10) {
            NavigationLink {
                if !isPrivate, let book, let source {
                    BookDetailView(book: book, source: source)
                } else {
                    ReadingUnavailableView("书源不可用", systemImage: "network.slash")
                        .navigationTitle("书籍详情")
                }
            } label: {
                HStack(spacing: 10) {
                    BookCoverArtwork(title: name, author: isPrivate ? "" : (book?.author ?? ""),
                                     remoteURL: isPrivate ? nil : (book?.customCoverUrl ?? book?.coverUrl), width: 40, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 3) {
                            Text(record.stage == .finished
                                 ? (record.failures.isEmpty ? "已下载 \(succeeded) 章" : "完成 \(succeeded) 章")
                                 : "已下载 \(succeeded) / \(record.total) 章")
                                .foregroundStyle(.secondary)
                            if !record.failures.isEmpty {
                                Text("· 失败 \(record.failures.count) 章").foregroundStyle(.red)
                            }
                        }.font(.system(size: 13).monospacedDigit())
                        GeometryReader { geometry in
                            let fraction = CGFloat(succeeded) / CGFloat(max(1, record.total))
                            Capsule().fill(ReadingTheme.accent.opacity(0.15))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(ReadingTheme.accent).frame(width: geometry.size.width * fraction)
                                }
                        }.frame(height: 3).accessibilityHidden(true)
                    }
                }
            }
            .disabled(isPrivate)
            if record.stage != .finished {
                Button {
                    if resume { downloads.resume(record.bookURL) }
                    else { downloads.pause(record.bookURL) }
                } label: {
                    Image(systemName: resume ? "play.fill" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(ReadingTheme.accent.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(ReadingTheme.accent)
                .accessibilityLabel(resume ? "继续" : "暂停")
            }
        }
    }
}
