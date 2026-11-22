import SwiftUI
import UniformTypeIdentifiers

struct BookshelfView: View {
    let startupBook: Book?
    @State private var showsStartupReader = false
    @State private var didOpenStartupReader = false

    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sources: SourceLibraryModel
    @State private var showsLocalImporter = false
    @State private var pendingLocalFiles: [LocalBookImportFile] = []
    @State private var pendingSingleTXT: LocalBookImportFile?
    @State private var selectedGroupID = BookGroup.idAll
    @State private var showsGroupManager = false
    @AppStorage("bookshelfLayout") private var bookshelfLayout = "grid3"
    @AppStorage("bookshelfLastGridLayout") private var lastGridLayout = "grid3"
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var selectedGroup: BookGroup {
        library.visibleGroups.first(where: { $0.id == selectedGroupID })
            ?? library.visibleGroups.first
            ?? BookGroup(groupId: BookGroup.idAll, groupName: "全部")
    }

    private var displayedBooks: [Book] { library.books(in: selectedGroup) }

    private var recentBook: Book? {
        displayedBooks.filter(BookReadingPresentation.hasStarted)
            .sorted { $0.durChapterTime > $1.durChapterTime }
            .first
    }

    private var shelfScrollView: some View {
        ScrollView {
            VStack(spacing: 0) {
                ReadingPageHeader(title: "书架") {
                    NavigationLink { SearchView(hidesPrivateBooks: true) } label: {
                        ReadingToolbarIcon(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索")
                    bookshelfMenu
                }
                if library.visibleGroups.count > 1 {
                    bookshelfGroups.padding(.bottom, 24)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    if displayedBooks.isEmpty {
                        EmptyBookshelfHero { showsLocalImporter = true }
                    } else {
                        if library.publicBooks.count >= 7, let book = recentBook {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("最近阅读")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                NavigationLink {
                                    BookshelfBookDestination(book: book, source: sources.sources.first { $0.bookSourceUrl == book.origin })
                                } label: {
                                    ContinueReadingCard(book: book)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("继续阅读，\(book.name)，\(BookReadingPresentation.position(book))")
                                .accessibilityValue(book.totalChapterNum > 0 ? BookReadingPresentation.progressLabel(book, includesPrefix: false) : "")
                                .accessibilityIdentifier("bookshelf.continue")
                            }
                            .frame(maxWidth: 600, alignment: .leading)
                            .padding(.bottom, 24)
                        }
                        bookshelfSummary
                        BookshelfItems(books: displayedBooks)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: displayedBooks.map(\.id))
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
    }

    var body: some View {
        Group {
            if #available(iOS 16.0, *) {
                shelfScrollView.refreshable {
                    await library.checkForUpdates(sources: sources.sources)
                }
            } else {
                shelfScrollView
            }
        }
        .background(ReadingTheme.canvas)
        .navigationTitle("书架")
        .navigationBarHidden(true)
        .readingNavigationDestination(isPresented: $showsStartupReader) {
            if let startupBook {
                BookshelfReadView(book: startupBook, source: sources.sources.first { $0.id == startupBook.origin })
            }
        }
        .onAppear(perform: openStartupBookIfNeeded)
        .onChange(of: startupBook?.bookUrl) { _ in openStartupBookIfNeeded() }
        .onAppear {
            PrivateBookAccess.shelfSession?.lock()
            PrivateBookAccess.shelfSession = nil
            if bookshelfLayout.hasPrefix("grid") { lastGridLayout = bookshelfLayout }
        }
        .onChange(of: bookshelfLayout) { value in
            if value.hasPrefix("grid") { lastGridLayout = value }
        }
        .readingLocalBookFileImporter(isPresented: $showsLocalImporter) { files in
            if files.count == 1, let file = files.first, file.url.pathExtension.lowercased() == "txt" {
                pendingSingleTXT = file
            } else { pendingLocalFiles = files }
        } onError: { error in
            library.reportError(error)
        }
        .sheet(item: $pendingSingleTXT) { file in
            TXTChapterPreviewView(file: file).environmentObject(library)
        }
        .fullScreenCover(isPresented: Binding(
            get: { !pendingLocalFiles.isEmpty },
            set: { if !$0 { pendingLocalFiles = [] } }
        )) {
            LocalBookImportReviewView(files: pendingLocalFiles) {
                pendingLocalFiles = []
            }
            .environmentObject(library)
        }
        .sheet(isPresented: $showsGroupManager) {
            BookGroupManagerView()
                .environmentObject(library)
        }
        .onChange(of: library.errorMessage) { error in
            guard let error else { return }
            Toast.reportFailure("本地书导入失败", category: "本地书", subject: "书架", reason: error)
            library.clearError()
        }
        .onChange(of: library.updateMessage) { message in
            guard let message else { return }
            Toast.show(message, kind: library.updateHadFailures ? .warning : .success)
            library.clearUpdateMessage()
        }
    }

    private func openStartupBookIfNeeded() {
        guard startupBook != nil, !didOpenStartupReader else { return }
        didOpenStartupReader = true
        showsStartupReader = true
    }

    private var bookshelfSummary: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(selectedGroupID == BookGroup.idAll ? "全部书籍" : selectedGroup.groupName)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("\(displayedBooks.count)本")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 0) {
                Button { bookshelfLayout = lastGridLayout } label: {
                    Image(systemName: "square.grid.2x2.fill")
                        .foregroundStyle(bookshelfLayout.hasPrefix("grid") ? ReadingTheme.accent : .secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("网格布局")
                .accessibilityAddTraits(bookshelfLayout.hasPrefix("grid") ? .isSelected : [])
                Button { bookshelfLayout = "list" } label: {
                    Image(systemName: "list.bullet")
                        .foregroundStyle(bookshelfLayout.hasPrefix("grid") ? .secondary : ReadingTheme.accent)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("列表布局")
                .accessibilityAddTraits(bookshelfLayout.hasPrefix("grid") ? [] : .isSelected)
            }
            .font(.system(size: 18, weight: .medium))
            .buttonStyle(.plain)
        }
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private var bookshelfMenu: some View {
        if library.isCheckingUpdates {
            ProgressView().controlSize(.small).frame(width: 44, height: 44)
        } else {
            Menu {
                Button("更新目录", systemImage: "arrow.clockwise") {
                    Task { await library.checkForUpdates(sources: sources.sources) }
                }
                Button("本地书", systemImage: "plus") { showsLocalImporter = true }
                Button("书架分组", systemImage: "rectangle.3.group") { showsGroupManager = true }
                Menu("书架布局", systemImage: "square.grid.2x2") {
                    layoutButton("列表", value: "list")
                    layoutButton("紧凑列表", value: "compact")
                    if horizontalSizeClass == .regular {
                        layoutButton("网格（自动列数）", value: lastGridLayout)
                    } else {
                        ForEach(2...6, id: \.self) { count in
                            layoutButton("\(count) 列宫格", value: "grid\(count)")
                        }
                    }
                }
                NavigationLink {
                    FileManagementView()
                } label: {
                    Label("文件管理", systemImage: "folder")
                }
                Divider()
                NavigationLink {
                    PrivateBookshelfView()
                } label: {
                    Label("私密书架", systemImage: "lock")
                }
            } label: {
                ReadingToolbarIcon(systemName: "ellipsis")
            }
            .accessibilityLabel("更多")
        }
    }

    private var bookshelfGroups: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                ForEach(library.visibleGroups) { group in
                    Button(group.groupName) { selectedGroupID = group.id }
                        .font(.subheadline.weight(selectedGroupID == group.id ? .semibold : .regular))
                        .foregroundStyle(selectedGroupID == group.id ? Color.primary : .secondary)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if selectedGroupID == group.id {
                                Rectangle().fill(ReadingTheme.accent).frame(height: 2)
                            }
                        }
                        .accessibilityAddTraits(selectedGroupID == group.id ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    @ViewBuilder
    private func layoutButton(_ title: String, value: String) -> some View {
        Button {
            bookshelfLayout = value
        } label: {
            if bookshelfLayout == value { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

struct BookshelfItems: View {
    let books: [Book]
    @AppStorage("bookshelfLayout") private var bookshelfLayout = "grid3"
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            if bookshelfLayout.hasPrefix("grid") {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 24) {
                    ForEach(books) { book in
                        BookshelfBookLink(book: book, compact: false, grid: true)
                    }
                }
            } else {
                ForEach(books) { book in
                    BookshelfBookLink(book: book, compact: bookshelfLayout == "compact", grid: false)
                    if book.id != books.last?.id {
                        Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                            .padding(.leading, bookshelfLayout == "compact" ? 54 : 66)
                    }
                }
            }
        }
    }

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 220 : 150, maximum: dynamicTypeSize.isAccessibilitySize ? 260 : 180), spacing: 24, alignment: .top)]
        }
        let count = Int(bookshelfLayout.dropFirst(4)) ?? 3
        let maximum = dynamicTypeSize.isAccessibilitySize ? 2 : 6
        return Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: max(2, min(count, maximum)))
    }
}

private struct BookshelfBookLink: View {
    @Environment(\.privateBookAccess) private var privateBookAccess
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sources: SourceLibraryModel
    let book: Book
    let compact: Bool
    let grid: Bool
    @State private var showsGroupSelector = false
    @State private var showsDownload = false

    private var source: BookSource? { sources.sources.first { $0.bookSourceUrl == book.origin } }

    var body: some View {
        NavigationLink {
            BookshelfBookDestination(book: book, source: source)
                .environment(\.privateBookAccess, privateBookAccess)
        } label: {
            if grid { BookshelfGridItem(book: book) }
            else { BookshelfRow(book: book, compact: compact) }
        }
        .buttonStyle(.plain)
        .contextMenu {
            NavigationLink {
                if let source { BookDetailView(book: book, source: source, fromShelf: true) }
                else { LocalBookDetailView(book: book) }
            } label: {
                Label("书籍信息", systemImage: "info.circle")
            }
            if book.origin != "local" {
                Button("下载", systemImage: "arrow.down.circle") { showsDownload = true }
            }
            Button("移至分组", systemImage: "rectangle.3.group") { showsGroupSelector = true }
            Section { PrivateShelfAction(book: book) }
            Button("移出书架", systemImage: "trash", role: .destructive) {
                Task { await library.remove(bookURL: book.bookUrl) }
            }
        }
        .readingSelectionSheet(isPresented: $showsGroupSelector) {
            BookGroupSelectView(book: book).environmentObject(library)
        }
        .readingSelectionSheet(isPresented: $showsDownload) {
            BookshelfDownloadView(book: book, source: source)
        }
    }
}

private struct BookshelfDownloadView: View {
    let book: Book
    let source: BookSource?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BookshelfReadViewModel()

    var body: some View {
        Group {
            if let source, let resolvedBook = model.resolvedBook, !model.chapters.isEmpty {
                BookDownloadView(book: resolvedBook, chapters: model.chapters, source: source,
                                 startIndex: resolvedBook.durChapterIndex)
            } else {
                ReadingNavigationStack {
                    Group {
                        if source == nil {
                            ReadingUnavailableView("无法打开下载", systemImage: "arrow.down.circle",
                                                   description: Text("当前书籍的书源不存在。"))
                        } else if let error = model.errorMessage {
                            ReadingUnavailableView {
                                Label("无法打开下载", systemImage: "arrow.down.circle")
                            } description: {
                                Text(error)
                            } actions: {
                                Button("重试") { Task { await model.load(book: book, source: source) } }
                            }
                        } else {
                            ProgressView("正在打开…")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { Color(uiColor: .systemGroupedBackground).ignoresSafeArea(.container) }
                    .navigationTitle("下载章节").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                }
            }
        }
        .task {
            if let source { await model.load(book: book, source: source) }
        }
    }
}

private struct BookshelfGridItem: View {
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geometry in
                BookCoverArtwork(
                    title: book.name,
                    author: book.author,
                    remoteURL: book.coverUrl,
                    width: geometry.size.width,
                    height: geometry.size.height
                )
            }
            .aspectRatio(0.70, contentMode: .fit)
            .frame(maxWidth: 180)
            .overlay(alignment: .bottomTrailing) { ShelfDownloadStatus(book: book, grid: true).padding(6) }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                if book.lastCheckCount > 0 {
                    Circle()
                        .fill(ReadingTheme.coral)
                        .frame(width: 7, height: 7)
                        .overlay { Circle().stroke(ReadingTheme.canvas, lineWidth: 2) }
                        .offset(x: 3, y: -3)
                        .accessibilityLabel("更新 \(book.lastCheckCount) 章")
                }
            }
            Text(book.name)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .padding(.top, 10)
            Text(book.author.isEmpty ? "未知作者" : book.author)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .padding(.top, 3)
            ReadingProgressLine(value: BookReadingPresentation.progress(book))
                .padding(.top, 12)
            Text(BookReadingPresentation.progressLabel(book))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .padding(.top, 7)
        }
    }
}

private struct BookshelfBookDestination: View {
    let book: Book
    let source: BookSource?

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-uiDemo"), book.origin != "local" {
            ReaderView(demoBook: book, chapters: DemoContent.readerChapters, initialIndex: 0, content: DemoContent.readerText)
        } else {
            BookshelfReadView(book: book, source: source)
        }
    }
}

private struct ContinueReadingCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let book: Book

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text(book.name)
                    .font(.title3.bold())
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)
                Text(book.author.isEmpty ? "未知作者" : book.author)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 7)
                Text(BookReadingPresentation.position(book))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.top, 12)
                if book.totalChapterNum > 0 {
                    HStack(spacing: 10) {
                        ReadingProgressLine(value: BookReadingPresentation.progress(book))
                        Text(BookReadingPresentation.progressLabel(book, includesPrefix: false))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)
                }
                HStack(spacing: 12) {
                    Text("继续阅读")
                    Image(systemName: "arrow.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.onAccent)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(ReadingTheme.accentFill, in: Capsule())
                .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !dynamicTypeSize.isAccessibilitySize {
                BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverUrl, width: 80, height: 116)
            }
        }
        .padding(16)
        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct BookGroupManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    @State private var newName = ""
    @State private var showsCreate = false
    @State private var editingGroup: BookGroup?
    @State private var editingName = ""

    private var customGroups: [BookGroup] {
        library.groups.filter { $0.groupId > 0 }.sorted { $0.order < $1.order }
    }

    var body: some View {
        ReadingNavigationStack {
            List {
                Section {
                    HStack {
                        Text("全部")
                        Spacer()
                        Text("系统分组").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("自定义分组") {
                    ForEach(customGroups) { group in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { group.show },
                                set: { visible in Task { await library.setGroupVisible(group, visible: visible) } }
                            )) {
                                Text(group.groupName)
                            }
                            Menu {
                                Button("重命名", systemImage: "pencil") {
                                    editingGroup = group
                                    editingName = group.groupName
                                }
                                if let index = customGroups.firstIndex(where: { $0.id == group.id }) {
                                    Button("上移", systemImage: "arrow.up") {
                                        Task { await library.moveGroups(from: IndexSet(integer: index), to: index - 1) }
                                    }.disabled(index == 0)
                                    Button("下移", systemImage: "arrow.down") {
                                        Task { await library.moveGroups(from: IndexSet(integer: index), to: index + 2) }
                                    }.disabled(index == customGroups.count - 1)
                                }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .accessibilityLabel("\(group.groupName)分组操作")
                            .buttonStyle(.borderless)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                Task { await library.deleteGroup(group) }
                            }
                        }
                    }
                    .onMove { offsets, destination in
                        Task { await library.moveGroups(from: offsets, to: destination) }
                    }
                }
            }
            .overlay {
                if customGroups.isEmpty {
                    ReadingUnavailableView("没有自定义分组", systemImage: "rectangle.3.group", description: Text("点右上角加号新建分组。"))
                }
            }
            .navigationTitle("书架分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("新建", systemImage: "plus") { newName = ""; showsCreate = true }
                }
            }
            .alert("新建分组", isPresented: $showsCreate) {
                TextField("分组名称", text: $newName)
                Button("取消", role: .cancel) {}
                Button("确定") { Task { await library.createGroup(name: newName) } }
            }
            .alert("编辑分组", isPresented: Binding(
                get: { editingGroup != nil },
                set: { if !$0 { editingGroup = nil } }
            )) {
                TextField("分组名称", text: $editingName)
                Button("取消", role: .cancel) { editingGroup = nil }
                Button("确定") {
                    guard let group = editingGroup else { return }
                    Task { await library.renameGroup(group, name: editingName) }
                    editingGroup = nil
                }
            }
        }
    }
}

private struct BookGroupSelectView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    let book: Book
    @State private var selected: Set<Int64>

    init(book: Book) {
        self.book = book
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
                        Task { await library.setBook(book, groupIDs: selected); dismiss() }
                    }
                }
            }
            .onAppear {
                selected = Set(customGroups.filter { (book.group & $0.groupId) != 0 }.map(\.groupId))
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct LocalBookImportReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    let files: [LocalBookImportFile]
    let onFinish: () -> Void
    @State private var selectedPaths: Set<String>
    @State private var isImporting = false
    @State private var singleTXT: LocalBookImportFile?

    private var urls: [URL] { files.map(\.url) }

    init(files: [LocalBookImportFile], onFinish: @escaping () -> Void) {
        self.files = files
        self.onFinish = onFinish
        _selectedPaths = State(initialValue: Set(files.map { $0.url.path }))
    }

    var body: some View {
        ReadingNavigationStack {
            List(urls, id: \.path) { url in
                Button {
                    if !selectedPaths.insert(url.path).inserted { selectedPaths.remove(url.path) }
                } label: {
                    HStack {
                        Image(systemName: selectedPaths.contains(url.path) ? "checkmark.square.fill" : "square")
                            .foregroundStyle(selectedPaths.contains(url.path) ? ReadingTheme.accent : .secondary)
                        VStack(alignment: .leading) {
                            Text(url.deletingPathExtension().lastPathComponent).foregroundStyle(.primary)
                            Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay { if isImporting { ProgressView("正在导入…") } }
            .navigationTitle("导入本地书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { finish() }.disabled(isImporting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selectedPaths.count == urls.count ? "取消全选" : "全选") {
                        if selectedPaths.count == urls.count { selectedPaths.removeAll() }
                        else { selectedPaths = Set(urls.map(\.path)) }
                    }
                    .disabled(isImporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        let selected = files.filter { selectedPaths.contains($0.url.path) }
                        if selected.count == 1, let file = selected.first, file.url.pathExtension.lowercased() == "txt" {
                            singleTXT = file
                            return
                        }
                        isImporting = true
                        Task {
                            await library.importPickedLocalFiles(selected)
                            finish()
                        }
                    }
                    .disabled(selectedPaths.isEmpty || isImporting)
                }
            }
        }
        .interactiveDismissDisabled(isImporting)
        .sheet(item: $singleTXT) { file in
            TXTChapterPreviewView(file: file) { _, _ in finish() }
                .environmentObject(library)
        }
    }

    private func finish() {
        onFinish()
        dismiss()
    }
}

private struct EmptyBookshelfHero: View {
    let onImport: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "books.vertical")
                .font(.system(size: 40, weight: .ultraLight))
                .foregroundStyle(ReadingTheme.accent)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("书架还是空的").font(.title3.weight(.semibold))
                Text("导入本地书，或添加书源后搜索书籍。")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 12) {
                Button("导入本地书", action: onImport)
                    .readingProminentButtonStyle()
                    .controlSize(.large)
                NavigationLink("添加书源") { SourceManagementView() }
                    .font(.subheadline)
                    .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}

private struct BookshelfRow: View {
    let book: Book
    var compact = false
    @ScaledMetric(relativeTo: .body) private var coverWidth = 52

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            BookCoverArtwork(
                title: book.name,
                author: book.author,
                remoteURL: book.coverUrl,
                width: compact ? 40 : coverWidth,
                height: compact ? 56 : coverWidth * 1.42
            )
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(book.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if book.lastCheckCount > 0 {
                        Text("+\(book.lastCheckCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.accent)
                            .fixedSize()
                            .accessibilityLabel("更新 \(book.lastCheckCount) 章")
                    }
                }
                HStack {
                    Text(book.author.isEmpty ? "作者信息缺失" : book.author)
                    Spacer(minLength: 0)
                    ShelfDownloadStatus(book: book, grid: false).fixedSize()
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !compact, book.totalChapterNum > 0 || !BookReadingPresentation.hasStarted(book),
                   let title = book.durChapterTitle, !title.isEmpty {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, compact ? 10 : 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(book.latestChapterTitle.map { "最新章节：\($0)" } ?? "")
    }
}

