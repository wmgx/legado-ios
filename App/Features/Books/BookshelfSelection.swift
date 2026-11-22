import SwiftUI

struct BookGroupSelectView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    let books: [Book]
    let onSave: ((Bool) -> Void)?
    @State private var saving = false
    @State private var selected: Set<Int64>

    init(books: [Book], onSave: ((Bool) -> Void)? = nil) {
        self.books = books
        self.onSave = onSave
        _selected = State(initialValue: [])
    }

    private var customGroups: [BookGroup] {
        library.groups.filter { $0.groupId > 0 }.sorted { $0.order < $1.order }
    }

    var body: some View {
        ReadingNavigationStack {
            List(customGroups) { group in
                Button {
                    if !selected.insert(group.id).inserted { selected.remove(group.id) }
                } label: {
                    HStack {
                        Text(group.groupName).foregroundStyle(.primary)
                        Spacer()
                        if selected.contains(group.id) { Image(systemName: "checkmark").foregroundStyle(ReadingTheme.accent) }
                    }
                }
            }
            .overlay {
                if customGroups.isEmpty {
                    ReadingUnavailableView("没有自定义分组", systemImage: "rectangle.3.group")
                }
            }
            .navigationTitle("移至分组")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        guard !saving else { return }
                        saving = true
                        Task {
                            let success = await library.setGroups(selected, for: Set(books.map(\.id)))
                            onSave?(success)
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                selected = library.commonGroupIDs(for: books)
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled()
    }
}

struct ShelfUpdateText: View {
    let count: Int
    var body: some View {
        Text("更新 \(count) 章").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.accent).fixedSize()
    }
}

struct ShelfUpdateBadge: View {
    let count: Int
    var body: some View {
        if count > 0 {
            let full = "更新 " + (count > 99 ? "99+" : String(count)) + " 章"
            let width = (full as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold)]).width
            GeometryReader { geometry in
                Text(geometry.size.width >= ceil(width) + 12 ? full : "更新")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(ReadingTheme.coral, in: Capsule())
                    .overlay { Capsule().stroke(ReadingTheme.canvas, lineWidth: 1.5) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("更新 \(count) 章")
        }
    }
}

struct ShelfSelectionCircle: View {
    let selected: Bool
    let grid: Bool
    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .resizable().symbolRenderingMode(.palette)
            .foregroundStyle(selected ? ReadingTheme.canvas : (grid ? Color.white : Color.secondary), ReadingTheme.accent)
            .frame(width: 22, height: 22)
            .shadow(color: grid && !selected ? .black.opacity(0.25) : .clear, radius: 2)
            .accessibilityHidden(true)
    }
}

struct SelectableShelfItem: View {
    let book: Book
    let grid: Bool
    let compact: Bool
    @Binding var selection: Set<String>
    var body: some View {
        let selected = selection.contains(book.id)
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.15)) {
                if selected { selection.remove(book.id) } else { selection.insert(book.id) }
            }
        } label: {
            Group {
                if grid { BookshelfGridItem(book: book, selected: selected) }
                else {
                    HStack(spacing: 12) {
                        ShelfSelectionCircle(selected: selected, grid: false)
                        BookshelfRow(book: book, compact: compact)
                    }
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct BookshelfSelection: View {
    let books: [Book]
    let finish: () -> Void
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sources: SourceLibraryModel
    @Environment(\.scenePhase) private var phase
    @State private var selection: Set<String> = []
    @State private var showsGroups = false
    @State private var groupSaveResult: Bool?
    @State private var confirmsRemoval = false
    @State private var showsItems = false
    @State private var busy = false
    private var selected: [Book] { books.filter { selection.contains($0.id) } }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if showsItems { BookshelfItems(books: books, selection: $selection) }
            }
            .animation(.easeInOut(duration: 0.25), value: books.map(\.id))
            .padding(.horizontal, 20).padding(.vertical)
            .frame(maxWidth: 1000).frame(maxWidth: .infinity)
        }
        .background { if !showsItems { ManagementFirstFrame { showsItems = true } } }
        .disabled(busy)
        .navigationTitle(selection.isEmpty ? "选择书籍" : "已选 \(selection.count) 本")
        .navigationBarTitleDisplayMode(.inline).navigationBarHidden(false)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(selection.count == books.count && !books.isEmpty ? "取消全选" : "全选") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selection = selection.count == books.count ? [] : Set(books.map(\.id))
                    }
                }.disabled(busy)
            }
            ToolbarItem(placement: .confirmationAction) { Button("完成", action: finish).font(.body.weight(.semibold)) }
        }
        .readingTabBarHidden()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 0) {
                Button { showsGroups = true } label: { action("移至分组", "rectangle.3.group") }
                Menu {
                    Button("从当前章下载 50 章") { download(whole: false) }
                    Button("下载全本") { download(whole: true) }
                } label: { action("下载", "arrow.down.circle") }
                Button {
                    let ids = selection
                    busy = true
                    Task { report(await library.setPrivate(ids, true), "已移入私密书架：\(ids.count) 本") }
                } label: { action("私密", "lock") }
                Button { confirmsRemoval = true } label: { action("移出", "trash").foregroundStyle(.red) }
                    .confirmationDialog("移出 \(selection.count) 本书？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button("移出书架", role: .destructive) {
                            let ids = selection
                            busy = true
                            Task { report(await library.remove(bookURLs: ids), "已移出 \(ids.count) 本") }
                        }
                        Button("取消", role: .cancel) {}
                    } message: { Text("阅读进度会一并删除。") }
            }
            .buttonStyle(.plain).disabled(selection.isEmpty || busy)
            .opacity(selection.isEmpty ? 0.35 : 1)
            .padding(.horizontal, 24).frame(minHeight: 54).background(.ultraThinMaterial)
        }
        .sheet(isPresented: $showsGroups, onDismiss: {
            guard let success = groupSaveResult else { return }
            groupSaveResult = nil
            report(success, "已移动 \(selection.count) 本")
        }) {
            BookGroupSelectView(books: selected) { groupSaveResult = $0 }.readingModalPresentation()
        }
        .onDisappear { if !showsGroups { finish() } }
        .onChange(of: phase) { if $0 == .background { finish() } }
    }

    private func action(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 20))
            Text(title).font(.system(size: 11))
        }.frame(maxWidth: .infinity, minHeight: 54).contentShape(Rectangle())
    }

    private func report(_ success: Bool, _ message: String) {
        if success {
            DiagnosticLog.shared.record(.info, category: "书架", message: message)
            Toast.show(message, kind: .success, minimumBarHeight: 54)
        } else {
            DiagnosticLog.shared.record(.warning, category: "书架", message: library.errorMessage ?? "保存失败")
            Toast.show("书架操作失败", kind: .warning, minimumBarHeight: 54)
            library.clearError()
        }
        finish()
    }

    private func download(whole: Bool) {
        let books = selected
        busy = true
        Task {
            let downloads = BookDownloadModel.shared
            var added = 0
            var failed = 0
            for book in books where book.origin != "local" && downloads.progress[book.id]?.stage.continuesAutomatically != true {
                let source = sources.sources.first { $0.id == book.origin && $0.enabled }
                let model = BookshelfReadViewModel()
                await model.load(book: book, source: source)
                guard let source, let resolved = model.resolvedBook else {
                    failed += 1
                    DiagnosticLog.shared.record(.warning, category: "书架", message: model.errorMessage ?? "下载书源不可用")
                    continue
                }
                await downloads.refresh(book: book)
                guard library.contains(book), downloads.progress[book.id]?.stage.continuesAutomatically != true else { continue }
                let cached = downloads.cachedURLs[book.id] ?? []
                let jobs = ChapterCachePlanner.plan(chapters: model.chapters, startIndex: whole ? 0 : resolved.durChapterIndex,
                                                     limit: whole ? nil : 50).filter { !cached.contains($0.chapter.url) }
                guard !jobs.isEmpty else { continue }
                downloads.start(book: resolved, source: source, jobs: jobs)
                added += 1
            }
            let skipped = books.count - added - failed
            var message = "已加入下载：\(added) 本" + (skipped > 0 ? "，跳过 \(skipped) 本" : "")
            if failed > 0 { message += "，失败 \(failed) 本" }
            DiagnosticLog.shared.record(failed > 0 ? .warning : .info, category: "书架", message: message)
            Toast.show(message, kind: failed > 0 ? .warning : .success, minimumBarHeight: 54)
            finish()
        }
    }
}
