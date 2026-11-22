import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var library: SourceLibraryModel
    @EnvironmentObject private var bookLibrary: BookLibraryModel
    private let hidesPrivateBooks: Bool
    let fixedSource: BookSource?
    private let initialKeyword: String
    @State private var keyword: String
    @StateObject private var model = SearchViewModel()
    private enum Sort: String, CaseIterable { case relevance = "相关度", sources = "源数量", latest = "最新更新" }
    @State private var sort: Sort = .relevance
    @State private var confirmsClear = false
    @State private var showsScope = false
    @State private var selectedGroups = Set<String>()
    @State private var selectedSourceID: String?
    @State private var didStartInitialSearch = false
    @State private var searchIsPresented = false
    @AppStorage("precisionSearch") private var precisionSearch = false

    init(fixedSource: BookSource? = nil, initialKeyword: String = "", hidesPrivateBooks: Bool = false) {
        self.hidesPrivateBooks = hidesPrivateBooks
        self.fixedSource = fixedSource
        self.initialKeyword = initialKeyword
        _keyword = State(initialValue: initialKeyword)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                switch model.state {
                case .idle:
                    idleContent
                case .searching where model.books.isEmpty:
                    initialLoadingView
                case .unavailable:
                    unavailableView
                case .empty:
                    emptyResultsView
                case .searching, .finished:
                    resultsContent
                }
                if model.state != .searching, !model.diagnostics.isEmpty { diagnosticsCard }

            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(ReadingTheme.canvas)
        .navigationTitle("搜索")
        .readingSearchable(text: $keyword, isPresented: $searchIsPresented, prompt: "书名或作者")
        .readingScrollDismissesKeyboard()
        .onSubmit(of: [.text, .search]) { startSearch() }
        .onDisappear {
            if model.state == .searching || model.isLoadingMore { model.cancel() }
        }
        .onChange(of: keyword) { value in
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.cancel(reset: true)
            }
        }
        .onChange(of: library.sources.count) { _ in
            guard !didStartInitialSearch,
                  !initialKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !library.sources.isEmpty else { return }
            didStartInitialSearch = true
            startSearch()
        }
        .task {
            await model.loadSearchKeywords()
            if initialKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, model.searchKeywords.isEmpty {
                searchIsPresented = true
            } else if !library.sources.isEmpty, !didStartInitialSearch {
                didStartInitialSearch = true
                startSearch()
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("精准搜索", isOn: $precisionSearch)
                    Button("分组或书源", systemImage: "scope") { searchIsPresented = false; showsScope = true }
                    NavigationLink {
                        SourceManagementView()
                    } label: {
                        Label("书源管理", systemImage: "network")
                    }
                    if model.state == .searching {
                        Button("停止搜索", systemImage: "stop.fill", role: .destructive) {
                            model.cancel()
                        }
                    } else if model.isPaused {
                        Button("继续搜索", systemImage: "play.fill") { model.resume() }
                    }
                } label: {
                    Label("搜索选项", systemImage: "slider.horizontal.3")
                }
                .accessibilityLabel("搜索选项")
                .accessibilityIdentifier("search.options")
            }
        }
        .confirmationDialog("清空搜索历史？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { changeHistory("已清空搜索历史") { try await model.clearSearchKeywords() } }
        }
        .readingSelectionSheet(isPresented: $showsScope) {
            SearchScopeSheet(
                sources: library.sources.filter(\.enabled),
                groups: library.groups,
                selectedGroups: $selectedGroups,
                selectedSourceID: $selectedSourceID
            )
        }
    }

    @ViewBuilder
    private var idleContent: some View {
        discoveryPrompt
        if keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !visibleSearchKeywords.isEmpty {
            searchHistoryView
        }
    }

    private var discoveryPrompt: some View {
        Button { searchIsPresented = true } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.body)
                    .foregroundStyle(ReadingTheme.accent)
                VStack(alignment: .leading, spacing: 6) {
                    Text("搜索书名或作者")
                        .font(.headline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("\(searchableSourceCount) 个书源 · \(scopeDisplay)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 20)
        }
        .buttonStyle(.plain)
    }

    private var initialLoadingView: some View {
        VStack(spacing: 12) {
            progressHeader
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
        }
    }

    private var progressHeader: some View {
        VStack(spacing: 6) {
            HStack {
                Text("已搜 \(model.completedSourceCount)/\(model.totalSourceCount) 源")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("停止") { model.cancel() }.font(.subheadline)
            }
            ProgressView(value: searchProgress).tint(ReadingTheme.accent)
        }
    }

    private var sortedBooks: [SearchBook] {
        switch sort {
        case .relevance: model.books
        case .sources: model.books.sorted { $0.origins.count > $1.origins.count }
        case .latest: model.books.sorted {
            ($0.latestUpdateTime ?? .distantPast) > ($1.latestUpdateTime ?? .distantPast)
        }
        }
    }

    private var resultsContent: some View {
        let books = sortedBooks.filter { !hidesPrivateBooks || !bookLibrary.isPrivateBook(named: $0.name) }
        return Group {
            if model.state == .searching || model.isLoadingMore { progressHeader }
            if model.isPaused { Button("继续", systemImage: "play.fill") { model.resume() } }
            Picker("结果排序", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("search.sort")
            ForEach(books, id: \.searchRowID) { book in
                NavigationLink {
                    SearchBookDestination(book: book, model: model)
                } label: {
                    SearchBookRow(book: book, onShelf: bookLibrary.matchingSearchBook(book) != nil)
                }
                .buttonStyle(.plain)
            }
            if sort == .relevance, model.state == .finished, model.hasMore, !model.isPaused {
                Color.clear.frame(height: 0)
                    .accessibilityHidden(true)
                    .id(model.books.last?.searchRowID)
                    .onAppear { model.loadMore() }
            }
            if sort != .relevance, model.hasMore, !model.isLoadingMore, !model.isPaused, model.state == .finished {
                Button("加载更多") { model.loadMore() }
            }
            if model.isLoadingMore {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在查找更多结果…").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else if !model.hasMore, model.state == .finished {
                Text("已经到底了")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        }
    }

    private var emptyResultsView: some View {
        SearchStateCard(
            title: model.isPaused ? "搜索已停止" : "没有找到“\(model.submittedKeyword)”",
            detail: emptyResultsDetail,
            systemImage: model.isPaused ? "pause.circle" : "book.closed"
        ) {
            if model.isPaused {
                Button("继续搜索", systemImage: "play.fill") { model.resume() }
                    .readingProminentButtonStyle()
            }
            Button("修改关键词", systemImage: "text.cursor") { searchIsPresented = true }
                .readingSecondaryButtonStyle()
        }
    }

    private var unavailableView: some View {
        SearchStateCard(
            title: "当前范围没有可搜索书源",
            detail: "请启用带搜索规则的书源，或调整当前搜索范围。",
            systemImage: "network.slash"
        ) {
            Button("调整范围", systemImage: "scope") { showsScope = true }
                .readingProminentButtonStyle()
            NavigationLink {
                SourceManagementView()
            } label: {
                Label("管理书源", systemImage: "network")
            }
            .readingSecondaryButtonStyle()
        }
    }

    private var searchProgress: Double {
        guard model.totalSourceCount > 0 else { return 0 }
        return Double(model.completedSourceCount) / Double(model.totalSourceCount)
    }

    private var emptyResultsDetail: String {
        if model.isPaused { return "你可以继续搜索剩余书源，或修改关键词重新搜索。" }
        if precisionSearch { return "试试更短的书名、作者名，或关闭精准搜索。" }
        return "试试更短的书名、作者名，或调整搜索范围。"
    }

    private var searchableSourceCount: Int {
        scopedSources.filter { $0.enabled && $0.searchUrl?.isEmpty == false }.count
    }

    private var diagnosticsCard: some View {
        DisclosureGroup("部分书源未返回结果（\(model.diagnostics.count)）") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.diagnostics.prefix(20)) { diagnostic in
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(diagnostic.message).font(.subheadline)
                            Text(diagnostic.code).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.top, 10)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private var searchHistoryView: some View {
        ReadingCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("搜索历史").font(.headline)
                    Spacer()
                    Button("清空") { confirmsClear = true }.font(.subheadline)
                }
                if #available(iOS 16, *) {
                    SearchHistoryFlow { historyTags }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), alignment: .leading)]) { historyTags }
                }
            }
        }
    }

    private var visibleSearchKeywords: [SearchKeyword] {
        model.searchKeywords.filter { !hidesPrivateBooks || !bookLibrary.isPrivateBook(named: $0.word) }
    }

    private var historyTags: some View {
        ForEach(visibleSearchKeywords.prefix(20)) { item in
            Button { keyword = item.word; startSearch() } label: {
                Text(item.word).font(.system(size: 13)).lineLimit(1)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(.secondary.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("删除", systemImage: "trash", role: .destructive) {
                    changeHistory("已删除搜索记录") { try await model.deleteSearchKeyword(item.word) }
                }
            }
        }
    }

    private func changeHistory(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await operation()
                DiagnosticLog.shared.record(category: "搜索历史", message: message)
                Toast.show(message)
            } catch {
                Toast.reportFailure("更新搜索历史失败", category: "搜索历史", subject: message, reason: error.localizedDescription)
            }
        }
    }

    private var scopedSources: [BookSource] {
        if var fixedSource { fixedSource.enabled = true; return [fixedSource] }
        let enabled = library.sources.filter(\.enabled)
        if let selectedSourceID { return enabled.filter { $0.id == selectedSourceID } }
        guard !selectedGroups.isEmpty else { return enabled }
        return enabled.filter { source in selectedGroups.contains(where: source.hasGroup) }
    }

    private var scopeDisplay: String {
        if let fixedSource { return fixedSource.bookSourceName }
        if let selectedSourceID, let source = library.sources.first(where: { $0.id == selectedSourceID }) { return source.bookSourceName }
        return selectedGroups.isEmpty ? "全部书源" : selectedGroups.sorted().joined(separator: ",")
    }

    private func startSearch() {
        let value = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        searchIsPresented = false
        model.search(keyword: value, sources: scopedSources, precision: precisionSearch)
    }
}

@available(iOS 16, *)
private struct SearchHistoryFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width + 8 }
        let positions = positions(width: width, subviews: subviews)
        return CGSize(width: width, height: (positions.last?.minY ?? -32) + 32)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, positions(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func positions(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        return subviews.map { view in
            let itemWidth = min(width, view.sizeThatFits(.unspecified).width)
            if x > 0, x + itemWidth > width { x = 0; y += 40 }
            defer { x += itemWidth + 8 }
            return CGRect(x: x, y: y, width: itemWidth, height: 32)
        }
    }
}

private struct SearchStateCard<Actions: View>: View {
    let title: String
    let detail: String
    let systemImage: String
    @ViewBuilder let actions: Actions

    var body: some View {
        ReadingCard {
            VStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 32))
                    .foregroundStyle(ReadingTheme.accent)
                    .frame(width: 64, height: 64)
                    .background(ReadingTheme.accentSoft.opacity(0.5), in: Circle())
                VStack(spacing: 5) {
                    Text(title).font(.headline).multilineTextAlignment(.center)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack(spacing: 10) { actions }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }
}

private struct SearchBookDestination: View {
    @EnvironmentObject private var library: SourceLibraryModel
    let book: SearchBook
    let model: SearchViewModel
    @State private var selection: (SearchBook, BookSource)?
    @State private var finished = false

    var body: some View {
        Group {
            if let (match, source) = selection {
                BookDetailView(searchBook: match, source: source, fromSearch: true)
            } else if !finished {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).navigationTitle(book.name)
            }
        }
        .task {
            guard !finished else { return }
            let scores = await SourceQuality.shared.scores()
            let variants = model.variants[BookSearchService.mergeIdentity(for: book)] ?? [book.origin: book]
            let available = library.sources.filter { variants[$0.id] != nil }
            if let source = available.max(by: { SourceQuality.rank(scores[$0.id]) < SourceQuality.rank(scores[$1.id]) }),
               let match = variants[source.id] {
                selection = (match, source)
            } else {
                Toast.reportFailure("书源已移除", category: "搜索", subject: book.name, reason: "没有可用的搜索结果书源")
            }
            finished = true
        }
    }
}

private struct SearchBookRow: View {
    let book: SearchBook
    let onShelf: Bool

    private var metadata: String {
        [book.author.isEmpty ? "作者信息缺失" : book.author, book.kind]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverURL, width: 48, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary).lineLimit(2)
                if onShelf { Text("已在书架").font(.caption).foregroundStyle(.secondary) }
                Text(metadata).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                if let latest = book.latestChapterTitle, !latest.isEmpty {
                    Text(latest).font(.system(size: 13)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text("\(book.origins.count) 个源").font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.secondary.opacity(0.12), in: Capsule())
                .fixedSize()
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5).padding(.leading, 60)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct SearchScopeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [BookSource]
    let groups: [String]
    @Binding var selectedGroups: Set<String>
    @Binding var selectedSourceID: String?
    @State private var mode = 0
    @State private var sourceFilter = ""
    @State private var filterIsPresented = false
    @State private var workingGroups: Set<String>
    @State private var workingSourceID: String?

    init(
        sources: [BookSource],
        groups: [String],
        selectedGroups: Binding<Set<String>>,
        selectedSourceID: Binding<String?>
    ) {
        self.sources = sources
        self.groups = groups
        _selectedGroups = selectedGroups
        _selectedSourceID = selectedSourceID
        _workingGroups = State(initialValue: selectedGroups.wrappedValue)
        _workingSourceID = State(initialValue: selectedSourceID.wrappedValue)
        _mode = State(initialValue: selectedSourceID.wrappedValue == nil ? 0 : 1)
    }

    var body: some View {
        ReadingNavigationStack {
            List {
                Picker("范围类型", selection: $mode) {
                    Text("分组").tag(0)
                    Text("书源").tag(1)
                }
                .pickerStyle(.segmented)

                Button("全部书源") {
                    selectedGroups.removeAll()
                    selectedSourceID = nil
                    dismiss()
                }

                if mode == 0 {
                    ForEach(groups, id: \.self) { group in
                        Button {
                            workingSourceID = nil
                            if !workingGroups.insert(group).inserted { workingGroups.remove(group) }
                        } label: {
                            HStack {
                                Text(group).foregroundStyle(.primary)
                                Spacer()
                                if workingGroups.contains(group) { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } else {
                    ForEach(filteredSources) { source in
                        Button {
                            workingGroups.removeAll()
                            workingSourceID = source.id
                            filterIsPresented = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(source.bookSourceName).foregroundStyle(.primary)
                                    Text(source.bookSourceUrl).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if workingSourceID == source.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("分组或书源")
            .navigationBarTitleDisplayMode(.inline)
            .readingSearchable(text: $sourceFilter, isPresented: $filterIsPresented, prompt: "筛选书源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        selectedGroups = workingGroups
                        selectedSourceID = workingSourceID
                        dismiss()
                    }
                }
            }
        }
    }

    private var filteredSources: [BookSource] {
        guard !sourceFilter.isEmpty else { return sources }
        return sources.filter {
            $0.bookSourceName.localizedCaseInsensitiveContains(sourceFilter)
                || $0.bookSourceUrl.localizedCaseInsensitiveContains(sourceFilter)
        }
    }
}

private extension SearchBook {
    var searchRowID: String { BookSearchService.mergeIdentity(for: self) }
}
