import SwiftUI

@MainActor
final class ExploreSourceViewModel: ObservableObject {
    enum State: Equatable { case idle, loading, ready, empty, failed }

    let source: BookSource
    @Published private(set) var kinds: [ExploreKind] = []
    @Published private(set) var selectedKind: ExploreKind?
    @Published private(set) var books: [SearchBook] = []
    @Published private(set) var diagnostics: [RuleDiagnostic] = []
    @Published private(set) var state: State = .idle
    @Published private(set) var isLoadingMore = false

    private let service: BookExploreService
    private var page = 1
    private var canLoadMore = false
    private var paginationTask: Task<Void, Never>?

    init(source: BookSource, service: BookExploreService = .init()) {
        self.source = source
        self.service = service
    }

    deinit { paginationTask?.cancel() }

    func load() async {
        guard state == .idle else { return }
        await reload()
    }

    func reload() async {
        paginationTask?.cancel()
        selectedKind = nil
        kinds = []
        books = []
        diagnostics = []
        page = 1
        canLoadMore = false
        state = .loading

        let report = await service.kinds(for: source)
        guard !Task.isCancelled else { return }
        kinds = report.kinds.filter { $0.navigableURL != nil }
        diagnostics = report.diagnostics
        guard let first = kinds.first else {
            state = diagnostics.contains(where: { $0.severity == .error }) ? .failed : .empty
            return
        }
        await select(kind: first)
    }

    func select(kind: ExploreKind) async {
        guard kind.navigableURL != nil else { return }
        paginationTask?.cancel()
        selectedKind = kind
        books = []
        diagnostics = []
        page = 1
        canLoadMore = false
        state = .loading

        if ProcessInfo.processInfo.arguments.contains("-uiDemo") {
            books = DemoContent.exploreBooks
            state = .ready
            canLoadMore = true
            return
        }

        let outcome = await service.explore(source: source, kind: kind, page: page)
        guard !Task.isCancelled, selectedKind?.id == kind.id else { return }
        diagnostics = outcome.diagnostics
        books = outcome.books
        canLoadMore = !outcome.books.isEmpty
        state = books.isEmpty ? (outcome.diagnostics.isEmpty ? .empty : .failed) : .ready
    }

    func loadNextPageIfNeeded(current book: SearchBook) {
        guard book.id == books.last?.id,
              canLoadMore,
              !isLoadingMore,
              let kind = selectedKind else { return }
        isLoadingMore = true
        let nextPage = page + 1
        paginationTask = Task { [service, source] in
            if ProcessInfo.processInfo.arguments.contains("-uiDemo") {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                canLoadMore = false
                isLoadingMore = false
                return
            }
            let outcome = await service.explore(source: source, kind: kind, page: nextPage)
            guard !Task.isCancelled, selectedKind?.id == kind.id else {
                isLoadingMore = false
                return
            }
            let knownURLs = Set(books.map(\.bookURL))
            books.append(contentsOf: outcome.books.filter { !knownURLs.contains($0.bookURL) })
            diagnostics += outcome.diagnostics
            page = nextPage
            canLoadMore = !outcome.books.isEmpty
            isLoadingMore = false
        }
    }
}

struct ExploreView: View {
    @EnvironmentObject private var sourceLibrary: SourceLibraryModel

    private var sources: [BookSource] {
        sourceLibrary.sources
            .filter { $0.enabled && $0.enabledExplore && !($0.exploreUrl?.isEmpty ?? true) }
            .sorted {
                if $0.customOrder != $1.customOrder { return $0.customOrder < $1.customOrder }
                return $0.bookSourceName.localizedStandardCompare($1.bookSourceName) == .orderedAscending
            }
    }

    @EnvironmentObject private var library: BookLibraryModel

    private var recentSources: [BookSource] {
        let recent = library.books.sorted { $0.durChapterTime > $1.durChapterTime }.map(\.origin)
        return Array(sources.filter { recent.contains($0.id) }.sorted {
            (recent.firstIndex(of: $0.id) ?? Int.max) < (recent.firstIndex(of: $1.id) ?? Int.max)
        }.prefix(3))
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: FindSelection = .search
    @State private var sourceFilter = ""

    private enum FindSelection: Hashable {
        case search, browse, rss, manage, source(String)
    }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular {
                tabletBrowser
            } else { ReadingNavigationStack { phoneHome } }
        }
    }

    private var tabletBrowser: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ReadingPageHeader(title: "找书") { EmptyView() }.padding(.horizontal, 16)
                TextField("筛选书源", text: $sourceFilter)
                    .textFieldStyle(.roundedBorder).padding(12)
                List {
                    Section {
                        sidebarButton("搜索书名或作者", icon: "magnifyingglass", destination: .search)
                            .accessibilityIdentifier("explore.search")
                        sidebarButton("按书源浏览", icon: "books.vertical", destination: .browse)
                        sidebarButton("RSS 订阅", icon: "dot.radiowaves.left.and.right", destination: .rss)
                    }
                    if !recentSources.isEmpty && sourceFilter.isEmpty {
                        Section("最近阅读的来源") {
                            ForEach(recentSources) { source in
                                sidebarButton(source.bookSourceName, icon: "clock", destination: .source(source.id))
                            }
                        }
                    }
                    Section("书源") {
                        ForEach(sources.filter { sourceFilter.isEmpty || $0.bookSourceName.localizedCaseInsensitiveContains(sourceFilter) || $0.bookSourceUrl.localizedCaseInsensitiveContains(sourceFilter) }) { source in
                            sidebarButton(source.bookSourceName, icon: "book", destination: .source(source.id))
                        }
                    }
                    Section {
                        sidebarButton("管理书源", icon: "gearshape", destination: .manage)
                    }
                }.listStyle(.sidebar)
            }
            .frame(width: 240)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("explore.sidebar")
            Divider()
            ReadingNavigationStack {
                tabletDestination.navigationBarHidden(false)
            }
            .id(selection)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ReadingTheme.canvas)
    }

    private func sidebarButton(_ title: String, icon: String, destination: FindSelection) -> some View {
        Button { selection = destination } label: {
            Label(title, systemImage: icon)
                .font(.body.weight(selection == destination ? .semibold : .regular))
                .foregroundStyle(selection == destination ? ReadingTheme.accent : ReadingTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 44)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var tabletDestination: some View {
        switch selection {
        case .search: SearchView()
        case .browse: ExploreSourceListView(sources: sources)
        case .rss: RSSHomeView()
        case .manage: SourceManagementView()
        case .source(let id):
            if let source = sources.first(where: { $0.id == id }) { ExploreSourceView(source: source) }
            else { ReadingUnavailableView("该书源已移除或停用", systemImage: "book.closed") }
        }
    }

    private var phoneHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ReadingPageHeader(title: "找书") { EmptyView() }
                VStack(alignment: .leading, spacing: 24) {
                    NavigationLink { SearchView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                            Text("搜索书名或作者")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .font(.body).foregroundStyle(ReadingTheme.ink)
                        .padding(18)
                        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("explore.search")
                    if sources.isEmpty {
                        ReadingUnavailableView {
                            Label("添加来源，开始找书", systemImage: "books.vertical")
                        } description: {
                            Text("本应用不提供在线书库。导入你信任的书源后，可搜索书籍或浏览该来源的分类。")
                        } actions: {
                            NavigationLink("添加书源") { SourceManagementView() }
                                .readingProminentButtonStyle()
                        }
                    } else {
                        if !recentSources.isEmpty {
                            Text("最近阅读的来源").font(.headline)
                            ForEach(recentSources) { source in
                                NavigationLink { ExploreSourceView(source: source) } label: {
                                    HStack(spacing: 12) {
                                        ExploreSourceRow(source: source)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                        NavigationLink { ExploreSourceListView(sources: sources) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("按书源浏览").font(.headline)
                                    Text("\(sources.count) 个来源 · 查看各自的分类与榜单")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }.foregroundStyle(ReadingTheme.ink).padding(18)
                                .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(.plain)
                    }
                    Divider()
                    NavigationLink { SourceManagementView() } label: {
                        Label("管理书源", systemImage: "globe").frame(minHeight: 44)
                    }
                    NavigationLink { RSSHomeView() } label: {
                        Label("RSS 订阅", systemImage: "dot.radiowaves.left.and.right").frame(minHeight: 44)
                    }
                }.padding(.horizontal, 20)
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
            .padding(.bottom, 32)
        }
        .background(ReadingTheme.canvas)
        .navigationBarHidden(true)
    }
}

private struct ExploreSourceListView: View {
    let sources: [BookSource]
    @State private var query = ""

    var body: some View {
        List {
            ForEach(sources.filter { query.isEmpty || $0.bookSourceName.localizedCaseInsensitiveContains(query)
                || $0.bookSourceUrl.localizedCaseInsensitiveContains(query) }) { source in
                NavigationLink { ExploreSourceView(source: source) } label: {
                    ExploreSourceRow(source: source)
                }
            }
        }
        .navigationTitle("按书源浏览")
        .navigationBarTitleDisplayMode(.inline)
        .readingSearchable(text: $query, prompt: "搜索书源名称或地址")
    }
}

private struct ExploreSourceRow: View {
    let source: BookSource

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: source.bookSourceType == 1 ? "headphones" : "books.vertical")
                .font(.system(size: 20))
                .foregroundStyle(ReadingTheme.accent)
                .frame(width: 44, height: 48)
                .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.bookSourceName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(source.groups.isEmpty ? (URL(string: source.bookSourceUrl)?.host ?? source.bookSourceUrl) : source.groups.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
}

private struct ExploreSourceView: View {
    @StateObject private var model: ExploreSourceViewModel

    init(source: BookSource) {
        _model = StateObject(wrappedValue: ExploreSourceViewModel(source: source))
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if model.kinds.count > 1 { kindPicker }
                content
                if model.isLoadingMore { ProgressView("继续加载…").padding(.vertical, 12) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(ReadingTheme.canvas)
        .navigationTitle(model.source.bookSourceName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .refreshable { await model.reload() }
    }

    private var kindPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.kinds) { kind in
                    Button(kind.title) { Task { await model.select(kind: kind) } }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .foregroundStyle(model.selectedKind?.id == kind.id ? Color.primary : .secondary)
                        .overlay(alignment: .bottom) {
                            if model.selectedKind?.id == kind.id {
                                Rectangle().fill(Color.primary).frame(height: 2)
                            }
                        }
                        .accessibilityAddTraits(model.selectedKind?.id == kind.id ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView("正在加载小说…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
        case .empty:
            ReadingUnavailableView(
                "暂无小说",
                systemImage: "books.vertical",
                description: Text("当前书源或分类暂时没有内容，可以下拉刷新。")
            )
            .padding(.vertical, 40)
        case .failed where model.books.isEmpty:
            ReadingUnavailableView(
                "加载失败",
                systemImage: "exclamationmark.triangle",
                description: Text(model.diagnostics.first?.message ?? "书源发现规则解析失败。")
            )
            .padding(.vertical, 40)
        default:
            ForEach(model.books) { book in
                NavigationLink {
                    BookDetailView(searchBook: book, source: model.source)
                } label: {
                    ExploreBookRow(book: book)
                }
                .buttonStyle(.plain)
                .onAppear { model.loadNextPageIfNeeded(current: book) }
            }
        }
    }
}

private struct ExploreBookRow: View {
    let book: SearchBook

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverURL, width: 52, height: 74)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)
                Text(book.author.isEmpty ? "未知作者" : book.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let kind = book.kind, !kind.isEmpty {
                    Text(kind)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let intro = book.intro, !intro.isEmpty {
                    Text(intro)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                .padding(.leading, 65)
        }
    }
}
