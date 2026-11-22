import SwiftUI

struct BookDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sourceLibrary: SourceLibraryModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var model: BookDetailViewModel
    @ObservedObject private var downloads = BookDownloadModel.shared
    @State private var showsDownload = false
    @State private var showsSourceSwitch = false
    @State private var showsRemoveConfirmation = false
    @State private var showsTableOfContents = false
    @State private var showsShelfSwitchConfirmation = false
    @State private var isSwitchingShelfSource = false
    @State private var isAddingToShelf = false
    @State private var switchError: String?
    private let searchResult: SearchBook?
    private var fromShelf = false

    init(searchBook: SearchBook, source: BookSource, fromSearch: Bool = false) {
        searchResult = fromSearch ? searchBook : nil
        _model = StateObject(wrappedValue: BookDetailViewModel(searchBook: searchBook, source: source))
    }

    init(book: Book, source: BookSource, fromShelf: Bool = false) {
        self.fromShelf = fromShelf
        searchResult = nil
        _model = StateObject(wrappedValue: BookDetailViewModel(book: book, source: source))
    }

    init(demoBook: Book, source: BookSource, chapters: [BookChapter]) {
        searchResult = nil
        _model = StateObject(wrappedValue: BookDetailViewModel(demoBook: demoBook, source: source, chapters: chapters))
    }

    private var shelfBook: Book? { searchResult.flatMap(library.matchingSearchBook) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                hero
                ReadingInlineError(switchError)
                Divider()
                if let intro = MetadataTextSanitizer().clean(model.book.intro), !intro.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("简介").font(.headline)
                        Text(intro.replacingOccurrences(of: #"^简介[：:]\s*"#, with: "", options: .regularExpression)).font(.subheadline).foregroundStyle(.secondary).lineSpacing(5)
                    }
                    Divider()
                }
                chapterCard
                if downloads.progress[model.book.bookUrl] != nil {
                    ReadingCard { BookDownloadProgressView(bookURL: model.book.bookUrl) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .background(ReadingTheme.canvas)
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("换源", systemImage: "arrow.triangle.2.circlepath") { showsSourceSwitch = true }
                        .disabled(sourceLibrary.sources.filter(\.enabled).count < 2)
                    Button("允许更新", systemImage: model.book.canUpdate ? "checkmark" : "circle") {
                        model.toggleCanUpdate()
                        Task { await saveCurrentBook() }
                    }
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task {
                            let oldURL = model.book.bookUrl
                            let wasInLibrary = library.contains(model.book)
                            await model.refresh(sources: sourceLibrary.sources)
                            if wasInLibrary, oldURL != model.book.bookUrl {
                                await library.replace(oldBookURL: oldURL, with: model.book)
                            } else if wasInLibrary {
                                await saveCurrentBook()
                            }
                        }
                    }
                    if model.source.loginUrl?.isEmpty == false {
                        NavigationLink {
                            SourceLoginView(source: model.source)
                        } label: {
                            Label("登录", systemImage: "person.badge.key")
                        }
                    }
                    ReadingShareLink(item: model.book.bookUrl) {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    if fromShelf, let stored = library.books.first(where: { $0.id == model.book.id }) {
                        Section { PrivateShelfAction(book: stored) { dismiss() } }
                    }
                    Divider()
                    Button("下载章节", systemImage: "arrow.down.circle") { showsDownload = true }
                        .disabled(model.chapters.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task {
            if let shelfBook, shelfBook.origin != model.source.id {
                await model.load(sources: sourceLibrary.sources)
                return
            }
            model.restoreSourceAfterReading(from: library.books, sources: sourceLibrary.sources)
            let oldURL = model.book.bookUrl
            let shouldPersistUpdate = library.contains(model.book)
            if let stored = library.books.first(where: { $0.bookUrl == oldURL }) {
                model.restoreLibraryBook(from: stored, sources: sourceLibrary.sources)
            }
            await model.load(sources: sourceLibrary.sources)
            if shouldPersistUpdate {
                if let stored = library.books.first(where: { $0.bookUrl == model.book.bookUrl }) {
                    model.restoreUserSettings(from: stored)
                    model.restoreReadingProgress(from: stored)
                }
                if oldURL != model.book.bookUrl {
                    guard shelfBook == nil else { return }
                    await library.replace(oldBookURL: oldURL, with: model.book)
                } else {
                    await saveCurrentBook()
                }
            }
        }
        .readingSelectionSheet(isPresented: $showsSourceSwitch) {
            ReadingNavigationStack {
                SourceSwitchView(book: model.book, sources: sourceLibrary.sources) { report, source in
                    let oldURL = model.book.bookUrl
                    downloads.pause(oldURL)
                    guard await library.replace(oldBookURL: oldURL, with: report.book, chapters: report.chapters) else { return false }
                    model.applySourceSwitch(report, source: source)
                    return true
                }
            }
        }
        .readingSelectionSheet(isPresented: $showsDownload) {
            BookDownloadView(book: model.book, chapters: model.chapters, source: model.source, startIndex: model.book.durChapterIndex)
        }
        .readingNavigationDestination(isPresented: $showsTableOfContents) {
            BookTableOfContentsView(book: model.book, chapters: model.chapters, source: model.source)
        }
        .confirmationDialog("从书架移除《\(model.book.name)》？", isPresented: $showsRemoveConfirmation) {
            Button("移出书架", role: .destructive) {
                Task { await library.remove(bookURL: model.book.bookUrl) }
            }
            Button("取消", role: .cancel) { }
        }
        .alert("换到「\(model.source.bookSourceName)」？", isPresented: $showsShelfSwitchConfirmation, presenting: shelfBook) { book in
            Button("取消", role: .cancel) { }
            Button("换源") { Task { await switchShelfSource(from: book) } }
        } message: { book in
            let chapter = book.durChapterIndex + 1
            let title = book.durChapterTitle?.replacingOccurrences(of: #"^第\s*0*\#(chapter)\s*章\s*"#,
                                                                   with: "", options: .regularExpression) ?? ""
            Text("书架中的《\(book.name)》目前使用「\(book.originName)」，读到第 \(chapter) 章\(title.isEmpty ? "" : "「\(title)」")。换源后会按章节名匹配，尽量保留阅读位置。")
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 18) {
                BookCoverArtwork(
                    title: model.book.name,
                    author: model.book.author,
                    remoteURL: model.book.coverUrl,
                    width: 88,
                    height: 126
                )
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.book.name).font(.title2.weight(.semibold)).lineLimit(3)
                    Text(model.book.author.isEmpty ? "未知作者" : model.book.author)
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let kind = BookDetailViewModel.displayedKind(model.book.kind) {
                        Text(kind)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.source.bookSourceName)
                            .font(.caption).foregroundStyle(.secondary)
                        if let shelfBook {
                            HStack(spacing: 6) {
                                Image(systemName: "books.vertical").font(.system(size: 12))
                                    .accessibilityHidden(true)
                                Text("书架中：\(shelfBook.originName) · 读到第 \(shelfBook.durChapterIndex + 1) 章")
                                    .font(.system(size: 13)).lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if let latest = model.book.latestChapterTitle, !latest.isEmpty {
                Text("最新：\(latest)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 12) { readingActions }
                } else {
                    HStack(spacing: 12) { readingActions }
                }
            }
            .controlSize(.large)
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private var readingActions: some View {
        let onShelf = library.contains(model.book)
        let sameSource = shelfBook?.origin == model.source.id
        BookReadingLink {
            if let shelfBook {
                BookshelfReadView(book: shelfBook, source: sourceLibrary.sources.first { $0.id == shelfBook.origin })
            } else {
                readingDestination
            }
        } label: {
            Text(shelfBook != nil || model.book.durChapterIndex > 0 || model.book.durChapterPos > 0 ? "继续阅读" : "开始阅读")
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .readingProminentButtonStyle()
        .disabled(isSwitchingShelfSource || (shelfBook == nil && model.chapters.isEmpty))
        Button {
            if shelfBook != nil {
                showsShelfSwitchConfirmation = true
            } else if onShelf {
                showsRemoveConfirmation = true
            } else {
                guard !isAddingToShelf else { return }
                isAddingToShelf = true
                Task {
                    defer { isAddingToShelf = false }
                    await saveCurrentBook()
                }
            }
        } label: {
            Group {
                if isAddingToShelf { ProgressView() }
                else {
                    Label(
                        shelfBook != nil && !sameSource ? "换到此来源" : (sameSource || onShelf ? "已在书架" : "加入书架"),
                        systemImage: shelfBook != nil && !sameSource ? "arrow.triangle.2.circlepath" : (sameSource || onShelf ? "checkmark" : "plus")
                    )
                }
            }
            .font(.subheadline)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, minHeight: 28)
        }
        .readingSecondaryButtonStyle()
        .disabled(sameSource || isAddingToShelf || isSwitchingShelfSource || (shelfBook != nil && model.state != .ready))
    }

    private func switchShelfSource(from book: Book) async {
        isSwitchingShelfSource = true
        defer { isSwitchingShelfSource = false }
        let source = model.source
        let service = BookSourceSwitchService()
        guard let report = await service.prepareSwitch(current: book, candidate: model.sourceSwitchCandidate,
                                                       source: source, persistsDirectory: false) else {
            switchError = "无法读取目标书源的目录或当前章节正文，请稍后重试。"
            return
        }
        guard shelfBook == book else {
            switchError = "书架条目已更新，请重试。"
            return
        }
        guard await library.replace(oldBookURL: book.bookUrl, with: report.book, chapters: report.chapters) else {
            switchError = library.errorMessage ?? "无法保存到书架，请重试。"
            library.clearError()
            return
        }
        model.applySourceSwitch(report, source: source)
    }

    @ViewBuilder
    private var readingDestination: some View {
        let index = min(max(model.book.durChapterIndex, 0), max(model.chapters.count - 1, 0))
        if ProcessInfo.processInfo.arguments.contains("-uiDemo") {
            ReaderView(demoBook: model.book, chapters: model.chapters, initialIndex: index, content: DemoContent.readerText)
        } else {
            ReaderView(book: model.book, chapters: model.chapters, initialIndex: index, source: model.source)
        }
    }

    private func saveCurrentBook() async {
        await library.addOrUpdate(model.book)
        if let stored = library.books.first(where: { $0.bookUrl == model.book.bookUrl }) {
            model.restoreReadingProgress(from: stored)
        }
    }

    private var chapterCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("目录").font(.headline)
                Spacer()
                Text("\(model.chapters.count) 章").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.bottom, 12)
            if model.state == .loading || model.state == .idle {
                HStack { Spacer(); ProgressView("正在解析目录…"); Spacer() }.padding(.vertical, 28)
            } else if model.state == .findingSource {
                HStack { Spacer(); ProgressView("当前源不可用，正在自动寻找可用源…"); Spacer() }
                    .padding(.vertical, 28)
            } else if model.state == .failed {
                ReadingUnavailableView(
                    "没有找到可用目录",
                    systemImage: "exclamationmark.arrow.triangle.2.circlepath",
                    description: Text("已自动尝试其他可搜索书源，可稍后刷新重试或手动换源。")
                )
                .padding(.vertical, 12)
            } else {
                ForEach(Array(model.chapters.filter { !$0.isVolume }.prefix(8).enumerated()), id: \.element.id) { offset, chapter in
                    if offset > 0 { Divider() }
                    if chapter.isVolume {
                        Text(chapter.title).font(.subheadline.bold()).foregroundStyle(ReadingTheme.accent)
                            .padding(.vertical, 12)
                    } else {
                        BookReadingLink {
                            ReaderView(
                                book: model.book,
                                chapters: model.chapters,
                                initialIndex: chapter.index,
                                source: model.source
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Text(String(format: "%02d", chapter.index + 1))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 28)
                                Text(chapter.title).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                                Spacer()
                                if chapter.isVip { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.orange) }
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if model.chapters.count > 8 {
                    Divider()
                    Button {
                        showsTableOfContents = true
                    } label: {
                        Label("查看全部目录", systemImage: "list.bullet")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                }
            }
        }
    }
}

private struct BookTableOfContentsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    @ObservedObject private var downloads = BookDownloadModel.shared
    @State private var showsDownload = false
    @State private var filter = 0
    let book: Book
    let chapters: [BookChapter]
    let source: BookSource
    @State private var searchText = ""
    @State private var descending = false

    private var readTitles: Set<String> {
        Set(library.books.first(where: { $0.bookUrl == book.bookUrl })?.readConfig?.readChapterTitles ?? book.readConfig?.readChapterTitles ?? [])
    }

    private var displayedChapters: [BookChapter] {
        let read = readTitles, cached = downloads.cachedURLs[book.bookUrl] ?? []
        let eligible = chapters.filter {
            if $0.isVolume { return filter == 0 }
            switch filter {
            case 1: return !read.contains($0.title)
            case 2: return read.contains($0.title)
            case 3: return cached.contains($0.url)
            case 4: return !cached.contains($0.url)
            default: return true
            }
        }
        let filtered = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? eligible
            : eligible.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
        return descending ? Array(filtered.reversed()) : filtered
    }

    var body: some View {
        let read = readTitles, cached = downloads.cachedURLs[book.bookUrl] ?? []
        // 以推入页面展示：目录信息量大，整页高度便于浏览，左滑返回详情。
        return ScrollViewReader { proxy in
            List(displayedChapters) { chapter in
                if chapter.isVolume {
                    Text(chapter.title).font(.headline).foregroundStyle(ReadingTheme.accent)
                } else {
                    BookReadingLink {
                        ReaderView(book: book, chapters: chapters, initialIndex: chapter.index, source: source)
                    } label: {
                        BookChapterStatusRow(chapter: chapter, isCurrent: chapter.index == book.durChapterIndex,
                                             isRead: read.contains(chapter.title), isDownloaded: cached.contains(chapter.url))
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
            }
            .readingSearchable(text: $searchText, prompt: "搜索章节")
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .readingTabBarHidden()
            .onAppear {
                if let current = chapters.first(where: { $0.index == book.durChapterIndex }) {
                    proxy.scrollTo(current.id, anchor: .center)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu("章节筛选", systemImage: "line.3.horizontal.decrease") {
                        Picker("章节状态", selection: $filter) {
                            Text("全部章节").tag(0)
                            Text("未读").tag(1)
                            Text("已读").tag(2)
                            Text("已下载").tag(3)
                            Text("可下载").tag(4)
                        }
                    }
                    Button("下载章节", systemImage: "arrow.down.circle") { showsDownload = true }
                        .labelStyle(.iconOnly)
                    Button(descending ? "正序" : "倒序", systemImage: "arrow.up.arrow.down") {
                        descending.toggle()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text(book.durChapterTitle ?? "尚未阅读").lineLimit(1)
                    Spacer()
                    Text("\(min(book.durChapterIndex + 1, chapters.count))/\(chapters.count)")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.bar)
            }
        }
        .task { await downloads.refresh(book: book) }
        .readingSelectionSheet(isPresented: $showsDownload) {
            BookDownloadView(book: book, chapters: chapters, source: source, startIndex: book.durChapterIndex)
        }
    }
}

private struct BookReadingLink<Destination: View, Label: View>: View {
    @ViewBuilder var destination: Destination
    @ViewBuilder var label: Label
    @State private var isPresented = false

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            Button { isPresented = true } label: { label }
                .fullScreenCover(isPresented: $isPresented) { destination }
        } else {
            NavigationLink { destination } label: { label }
        }
    }
}
