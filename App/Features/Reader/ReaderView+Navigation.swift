import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 正文编辑、目录抽屉、正文搜索、书签与回到刚才
extension ReaderView {
    var contentEditor: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $editedContent)
                    .font(.body.monospaced())
                    .padding(8)
                if let contentEditError {
                    Text(contentEditError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                }
            }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showsContentEditor = false }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("重置") { refreshEditorFromSource() }
                    Button("保存") { saveEditedContent() }
                        .disabled(editedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    func selectionRuleEditor(_ rule: ReplaceRule) -> some View {
        ReplaceRuleEditorView(rule: rule, sampleTitle: model.title, sampleContent: model.content,
                              bookName: model.book.name, sourceURL: book.origin, readerBackground: readerChromeBackground) { _ in
            if !model.usesReplaceRules {
                let updated = model.toggleReplaceRules(position: readerPosition)
                Task { await library.addOrUpdate(updated) }
            } else { model.select(index: model.currentIndex, position: readerPosition) }
        }.environmentObject(replaceRules).readingFormPresentation()
    }

    func addPurificationRule(_ selected: String) {
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        stopSpeechIfNeeded()
        isAutoReading = false
        var rule = ReplaceRule(id: Int64(Date().timeIntervalSince1970 * 1000),
                               name: "净化：" + String(selected.replacingOccurrences(of: "\n", with: " ").prefix(20)), pattern: selected)
        rule.isRegex = false
        rule.scope = model.book.name
        selectionRule = rule
    }

    func refreshCurrentChapter() {
        showsReaderMenu = false
        stopSpeechIfNeeded()
        Task {
            await model.load(rules: replaceRules.rules, forceRefresh: true)
            if await recoverCurrentChapter() { return }
            readerPosition = min(readerPosition, model.content.utf16.count)
        }
    }

    func refreshEditorFromSource() {
        contentEditError = nil
        Task {
            await model.load(rules: replaceRules.rules, forceRefresh: true)
            editedContent = model.content
            if let error = model.diagnostics.first(where: { $0.severity == .error }) {
                contentEditError = error.message
            }
        }
    }

    func saveEditedContent() {
        contentEditError = nil
        Task {
            do {
                try await model.saveEditedContent(editedContent)
                readerPosition = min(readerPosition, editedContent.utf16.count)
                showsContentEditor = false
            } catch {
                contentEditError = error.localizedDescription
            }
        }
    }

    struct TOCPosition: Equatable {
        let currentID: String?
        let chapters: [BookChapter]
        let descending: Bool
        let filter: Int
        let search: String
        let cached: Set<String>
        let locateRevision: Int
    }

    func openTableOfContents() {
        guard !showsTableOfContents else { return }
        tocSearch = ""
        tocDrag = 0
        showsDrawerBookmarks = false
        tocPrepared = false
        tocPositioned = nil
        tocAnimationFinished = false
        tocAcceptsRepeatTap = false
        let opening = UUID()
        tocOpening = opening
        if #available(iOS 17, *) {
            withAnimation(.easeOut(duration: 0.24), completionCriteria: .removed) {
                showsReaderMenu = false
                showsTableOfContents = true
            } completion: {
                guard showsTableOfContents, tocOpening == opening else { return }
                tocAnimationFinished = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.24)) {
                showsReaderMenu = false
                showsTableOfContents = true
            }
        }
    }

    func closeTableOfContents() {
        withAnimation(.easeOut(duration: 0.24)) { showsTableOfContents = false }
    }

    var tableOfContentsDrawer: some View {
        GeometryReader { geometry in
            let width = min(420, geometry.size.width * 0.88)
            ZStack(alignment: .leading) {
                Button(action: closeTableOfContents) {
                    Color.black.opacity(0.35).ignoresSafeArea()
                }
                .buttonStyle(.plain).accessibilityLabel("关闭目录")
                .opacity(showsTableOfContents ? 1 : 0)

                ZStack {
                    if tocPrepared {
                        tableOfContents
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .background(readerChromeBackground, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.2), radius: 16, x: 4)
                .offset(x: showsTableOfContents ? tocDrag : -width)
                .opacity(showsTableOfContents || tocPrepared ? 1 : 0)
                .simultaneousGesture(DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        tocDrag = min(value.translation.width, 0)
                    }
                    .onEnded { value in
                        if tocDrag < -70 || (tocDrag < 0 && value.predictedEndTranslation.width < -120) {
                            closeTableOfContents()
                        }
                        withAnimation(.easeOut(duration: 0.2)) { tocDrag = 0 }
                    })
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { closeTableOfContents() }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(showsTableOfContents ? "reader.toc.drawer" : "")
                .task(id: tocOpening) {
                    guard showsTableOfContents else { return }
                    // Let the drawer shell draw before constructing its table.
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    guard !Task.isCancelled, showsTableOfContents else { return }
                    tocPrepared = true
                    // Cover the rest of a same-coordinate double tap after the slide.
                    try? await Task.sleep(nanoseconds: 304_000_000)
                    guard !Task.isCancelled, showsTableOfContents else { return }
                    if #unavailable(iOS 17) { tocAnimationFinished = true }
                    tocAcceptsRepeatTap = true
                    await downloads.refresh(book: book)
                }
            }
            .allowsHitTesting(showsTableOfContents)
            .accessibilityHidden(!showsTableOfContents)
            .task(id: showsTableOfContents) {
                guard !showsTableOfContents, tocPrepared else { return }
                try? await Task.sleep(nanoseconds: 240_000_000)
                guard !Task.isCancelled else { return }
                tocPrepared = false
            }
        }
    }

    var tableOfContents: some View {
        let read = tocPrepared ? readChapterTitles : []
        let cached = downloads.cachedURLs[book.bookUrl] ?? []
        let chapters = tocPrepared && !showsDrawerBookmarks ? tocChapters(read: read, cached: cached) : []
        let position = TOCPosition(currentID: model.currentChapter?.id, chapters: chapters,
                                   descending: tocDescending, filter: tocFilter, search: tocSearch,
                                   cached: tocFilter >= 3 ? cached : [], locateRevision: tocLocateRevision)
        let canSelect = tocAnimationFinished && tocAcceptsRepeatTap
        let rowsReady = canSelect && tocPositioned == position
        let tabsReady = canSelect && (tocPositioned != nil || model.chapters.isEmpty)
        let opening = tocOpening
        let bookmarks = showsDrawerBookmarks ? activity.bookmarks(for: book) : []
        return Group {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        HStack(alignment: .firstTextBaseline, spacing: 20) {
                            contentsTab("目录", identifier: "reader.contents.tab.toc", bookmarks: false)
                            contentsTab("书签", identifier: "reader.contents.tab.bookmarks", bookmarks: true)
                        }
                        .disabled(!tabsReady)
                        Spacer()
                        Button(action: closeTableOfContents) {
                            Image(systemName: "xmark").frame(width: 36, height: 36)
                        }.accessibilityLabel("关闭")
                    }
                    HStack {
                        Text(book.name).lineLimit(1)
                        Spacer(minLength: 8)
                        if showsDrawerBookmarks {
                            Text(bookmarks.isEmpty ? "暂无书签" : "\(bookmarks.count) 个书签").monospacedDigit()
                        } else if !model.chapters.isEmpty {
                            Text("\(tocReadableChapterCount) 章").monospacedDigit()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if !showsDrawerBookmarks {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("搜索章节", text: $tocSearch)
                                .textInputAutocapitalization(.never).disableAutocorrection(true)
                                .submitLabel(.search)
                            if !tocSearch.isEmpty {
                                Button { tocSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .accessibilityLabel("清除章节搜索")
                            }
                        }
                        .font(.subheadline).padding(10)
                        .background(.primary.opacity(0.06), in: Capsule())
                        .disabled(!canSelect)
                        HStack(spacing: 4) {
                            Button {
                                tocSearch = ""; tocFilter = 0
                                tocLocateRevision &+= 1
                            } label: { Image(systemName: "location").frame(width: 40, height: 40) }
                            .accessibilityLabel("定位当前章节").disabled(model.currentChapter == nil)
                            Menu {
                                Picker("章节状态", selection: $tocFilter) {
                                    Text("全部章节").tag(0)
                                    Text("未读").tag(1)
                                    Text("已读").tag(2)
                                    Text("已下载").tag(3)
                                    Text("可下载").tag(4)
                                }
                            } label: {
                                Label(["全部章节", "未读", "已读", "已下载", "可下载"][tocFilter], systemImage: "line.3.horizontal.decrease")
                            }.accessibilityLabel("筛选章节")
                            Spacer(minLength: 0)
                            Button { tocDescending.toggle() } label: {
                                Image(systemName: "arrow.up.arrow.down").frame(width: 40, height: 40)
                            }.accessibilityLabel(tocDescending ? "切换为正序" : "切换为倒序")
                            if book.origin == "local", URL(string: book.bookUrl)?.pathExtension.lowercased() == "txt" {
                                RechapterMenu(book: model.bookForSourceSwitch(position: readerPosition),
                                              currentChapter: model.currentChapter) { saved, chapters in
                                    stopSpeechIfNeeded()
                                    isAutoReading = false
                                    closeTableOfContents()
                                    model.applyLocalDirectory(book: saved, chapters: chapters)
                                    readerPosition = saved.durChapterPos
                                    readerJumpPosition = nil
                                    readerPageRanges = []
                                    readerRenderRevision &+= 1
                                }
                            } else if book.origin != "local" {
                                Button {
                                    closeTableOfContents()
                                    showsDownloads = true
                                } label: {
                                    Image(systemName: "arrow.down.circle").frame(width: 40, height: 40)
                                }.accessibilityLabel("下载章节")
                                    .disabled(!sourceLibrary.sources.contains(where: { $0.id == book.origin }))
                            }
                        }
                        .font(.subheadline)
                        .disabled(!canSelect)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
                Divider()
                if showsDrawerBookmarks {
                    drawerBookmarks(bookmarks)
                        .disabled(!tabsReady)
                } else if tocPrepared && !model.chapters.isEmpty {
                    let target = position.search.isEmpty && position.filter == 0
                        ? chapters.firstIndex(where: { $0.id == position.currentID }) : nil
                    TOCChapterTable(
                        position: position, target: target,
                        interactive: rowsReady, read: read, cached: cached, allDownloaded: book.origin == "local",
                        onPositioned: {
                            guard tocOpening == opening, showsTableOfContents else { return }
                            tocPositioned = position
                        }
                    ) { chapter in
                        if chapter.isVolume {
                            Text(chapter.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            let isCurrent = chapter.id == position.currentID
                            Button { selectTOCChapter(chapter) } label: {
                                BookChapterStatusRow(chapter: chapter, isCurrent: isCurrent,
                                                     isRead: read.contains(chapter.title),
                                                     isDownloaded: book.origin == "local" || cached.contains(chapter.url),
                                                     compactDownloadStatus: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier(isCurrent ? "reader.toc.current" : "reader.toc.chapter.\(chapter.index)")
                        }
                    }
                    .opacity(tocPositioned == position ? 1 : 0)
                    .accessibilityHidden(tocPositioned != position)
                    .overlay {
                        if tocPositioned != position { ProgressView() }
                        else if chapters.isEmpty {
                            Text("没有符合条件的章节").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let progress = downloads.progress[book.bookUrl], progress.stage != .finished || !progress.failures.isEmpty {
                    BookDownloadProgressView(bookURL: book.bookUrl).padding(16).background(ReadingTheme.groupedCanvas)
                }
            }
            .foregroundStyle(.primary).tint(.primary)
            .background(readerChromeBackground)
        }
    }

    private func selectTOCChapter(_ chapter: BookChapter) {
        guard let index = model.chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
        detachSpeechPosition()
        saveProgress(immediate: true)
        readerJumpPosition = nil
        pendingChapter = nil
        spreadStarts[index] = 0
        previousSpreads[index] = nil
        model.select(index: index)
        readerPosition = 0
        closeTableOfContents()
    }

    private func contentsTab(_ title: String, identifier: String, bookmarks: Bool) -> some View {
        let isSelected = showsDrawerBookmarks == bookmarks
        return Button {
            if showsDrawerBookmarks && !bookmarks { tocPositioned = nil }
            showsDrawerBookmarks = bookmarks
        } label: {
            Text(title)
                .font(isSelected ? .title3.weight(.bold) : .system(size: 18))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private func drawerBookmarks(_ bookmarks: [Bookmark]) -> some View {
        if bookmarks.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "bookmark").font(.system(size: 32)).accessibilityHidden(true)
                Text("还没有书签").font(.system(size: 15))
                Text("阅读时点顶部的书签图标即可添加")
                    .font(.system(size: 13)).foregroundStyle(Color(uiColor: .tertiaryLabel))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(bookmarks) { bookmark in
                Button { jump(to: bookmark) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(bookmark.chapterName.isEmpty ? "第 \(bookmark.chapterIndex + 1) 章" : bookmark.chapterName)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            if bookmark.resolvedChapterIndex(in: model.chapters) == model.currentIndex {
                                Text("· 本章").font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                        Text(bookmark.bookText.isEmpty ? "章内书签" : bookmark.bookText)
                            .font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .overlay(alignment: .bottom) { Rectangle().fill(ReadingTheme.separator).frame(height: 0.5) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("删除书签", systemImage: "trash", role: .destructive) {
                        Task { await activity.removeBookmark(bookmark) }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
            .listStyle(.plain).readingScrollContentBackgroundHidden()
        }
    }

    var tocReadableChapterCount: Int {
        model.chapters.filter { !$0.isVolume }.count
    }

    var contentSearchSheet: some View {
        ReadingNavigationStack {
            Group {
                if contentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReadingUnavailableView("搜索正文", systemImage: "magnifyingglass", description: Text("输入本章正文关键字"))
                } else if contentSearchResults.isEmpty {
                    ReadingUnavailableView.search(text: contentSearchQuery)
                } else {
                    List(contentSearchResults) { paragraph in
                        Button {
                            rememberReturnPoint()
                            detachSpeechPosition()
                            readerPosition = paragraph.id
                            readerJumpPosition = nil
                            let generation = model.chapterLoadGeneration
                            DispatchQueue.main.async {
                                guard model.chapterLoadGeneration == generation else { return }
                                readerJumpPosition = paragraph.id
                            }
                            showsContentSearch = false
                        } label: {
                            Text(paragraph.text)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .readingScrollContentBackgroundHidden()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(readerChromeBackground)
            .foregroundStyle(readerChromeTint)
            .navigationTitle("正文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .readingSearchable(text: $contentSearchQuery, prompt: "搜索本章")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showsContentSearch = false }
                }
            }
        }
    }

    var contentSearchResults: [ReaderParagraph] {
        let query = contentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return model.paragraphs.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var readChapterTitles: Set<String> {
        let saved = library.books.first(where: { $0.bookUrl == book.bookUrl })?.readConfig?.readChapterTitles
        return Set(saved ?? book.readConfig?.readChapterTitles ?? []).union(visitedChapters)
    }

    func tocChapters(read: Set<String>, cached: Set<String>) -> [BookChapter] {
        let eligible = model.chapters.filter { chapter in
            if chapter.isVolume { return tocFilter == 0 }
            switch tocFilter {
            case 1: return !read.contains(chapter.title)
            case 2: return read.contains(chapter.title)
            case 3: return book.origin == "local" || cached.contains(chapter.url)
            case 4: return book.origin != "local" && !cached.contains(chapter.url)
            default: return true
            }
        }
        let query = tocSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? eligible : eligible.filter { $0.title.localizedCaseInsensitiveContains(query) }
        return tocDescending ? Array(filtered.reversed()) : filtered
    }

    var bookmarksSheet: some View {
        ReadingNavigationStack {
            Group {
                let bookmarks = activity.bookmarks(for: book)
                if bookmarks.isEmpty {
                    ReadingUnavailableView(
                        "本书还没有书签",
                        systemImage: "bookmark",
                        description: Text("阅读时点击顶部书签按钮即可记录当前位置。")
                    )
                } else {
                    List(bookmarks) { bookmark in
                        Button {
                            jump(to: bookmark)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(bookmark.chapterName).font(.headline).foregroundStyle(.primary)
                                if !bookmark.bookText.isEmpty {
                                    Text(bookmark.bookText).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                                }
                                Text("位置 \(bookmark.chapterPosition)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) { Task { await activity.removeBookmark(bookmark) } }
                        }
                    }
                }
            }
            .readingScrollContentBackgroundHidden()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(readerChromeBackground)
            .foregroundStyle(readerChromeTint)
            .navigationTitle("书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showsBookmarks = false } } }
        }
    }

    var bookmarkSaved: Bool {
        let page = currentPage - 1
        let range = pageAnimation != 3 && readerPageRanges.indices.contains(page) ? readerPageRanges[page] : nil
        return !model.bookmarks(at: readerPosition, in: activity.bookmarks, pageRange: range).isEmpty
    }

    func addBookmark() {
        guard !isSavingBookmark, !bookmarkSaved, let chapter = model.currentChapter else { return }
        let currentBook = book
        let position = readerPosition
        let content = model.content
        isSavingBookmark = true
        Task {
            defer { isSavingBookmark = false }
            await activity.addBookmark(
                book: currentBook,
                chapter: chapter,
                position: position,
                content: content
            )
        }
    }

    func jump(to bookmark: Bookmark) {
        guard let index = bookmark.resolvedChapterIndex(in: model.chapters) else { return }
        stopSpeechIfNeeded()
        pendingChapter = nil
        saveProgress(immediate: true)
        spreadStarts[index] = bookmark.chapterPosition
        previousSpreads[index] = nil
        model.select(index: index, position: bookmark.chapterPosition)
        readerPosition = bookmark.chapterPosition
        readerJumpPosition = nil
        showsBookmarks = false
        closeTableOfContents()
    }

    /// 只在拖进度条、正文搜索这类"临时跳过去看看"的操作后记录；目录和书签属于明确跳转，不提供返回。
    func rememberReturnPoint() {
        if returnPoint == nil {
            returnPoint = .init(chapter: model.currentIndex, position: readerPosition)
        }
        returnPointGeneration &+= 1
    }

    func returnToPreviousPosition() {
        guard let point = returnPoint, model.chapters.indices.contains(point.chapter) else { return }
        returnPoint = nil
        stopSpeechIfNeeded()
        pendingChapter = nil
        saveProgress(immediate: true)
        showsReaderMenu = false
        if point.chapter == model.currentIndex, model.hasLoadedCurrentChapter {
            readerPosition = point.position
            readerJumpPosition = nil
            let generation = model.chapterLoadGeneration
            DispatchQueue.main.async {
                guard model.chapterLoadGeneration == generation else { return }
                readerJumpPosition = point.position
            }
        } else {
            spreadStarts[point.chapter] = point.position
            previousSpreads[point.chapter] = nil
            model.select(index: point.chapter, position: point.position)
            readerPosition = point.position
            readerJumpPosition = nil
        }
    }
}

// UIKit can jump by row index without instantiating the SwiftUI views above the target.
private struct TOCChapterTable<Row: View>: UIViewRepresentable {
    let position: ReaderView.TOCPosition
    let target: Int?
    let interactive: Bool
    let read: Set<String>
    let cached: Set<String>
    let allDownloaded: Bool
    let onPositioned: () -> Void
    @ViewBuilder let row: (BookChapter) -> Row

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ChapterTable {
        let table = ChapterTable(frame: .zero, style: .plain)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.register(ChapterCell.self, forCellReuseIdentifier: "chapter")
        table.separatorStyle = .none
        table.backgroundColor = .clear
        table.estimatedRowHeight = 54
        table.rowHeight = UITableView.automaticDimension
        table.contentInsetAdjustmentBehavior = .never
        table.keyboardDismissMode = .interactive
        table.allowsSelection = false
        return table
    }

    func updateUIView(_ table: ChapterTable, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        table.isUserInteractionEnabled = interactive
        table.accessibilityElementsHidden = !interactive
        if coordinator.positioned != position {
            coordinator.positioned = position
            let initialWidth = table.bounds.width
            table.reloadData()
            table.afterLayout = { [weak table, weak coordinator] in
                guard let table, let coordinator, coordinator.positioned == position else { return }
                guard let target else {
                    table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
                    table.layoutIfNeeded()
                    onPositioned()
                    return
                }
                // The first reload may have happened before SwiftUI proposed the table width.
                if table.bounds.width != initialWidth {
                    table.reloadData()
                    table.layoutIfNeeded()
                }
                table.scrollToRow(at: IndexPath(row: target, section: 0), at: .middle, animated: false)
                table.layoutIfNeeded()
                onPositioned()
            }
            table.setNeedsLayout()
        } else if previous.read != read || previous.cached != cached {
            for cell in table.visibleCells {
                if let index = table.indexPath(for: cell), let chapterCell = cell as? ChapterCell {
                    coordinator.configure(chapterCell, at: index)
                }
            }
        }
    }

    @MainActor final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var parent: TOCChapterTable
        var positioned: ReaderView.TOCPosition?

        init(parent: TOCChapterTable) { self.parent = parent }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { parent.position.chapters.count }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "chapter", for: indexPath) as? ChapterCell else {
                preconditionFailure("Missing chapter cell registration")
            }
            configure(cell, at: indexPath)
            return cell
        }

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            let chapter = parent.position.chapters[indexPath.row]
            guard tableView.bounds.width > 32 else { return chapter.isVolume ? 44 : 54 }
            let preferred = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: tableView.traitCollection)
            let highlighted = chapter.id == parent.position.currentID
            let title = UIFont.systemFont(ofSize: preferred.pointSize, weight: highlighted || chapter.isVolume ? .semibold : .regular)
            let width = max(1, tableView.bounds.width - 32 - (chapter.isVip && !chapter.isVolume ? 22 : 0))
            let attributes = [NSAttributedString.Key.font: title]
            let label = chapter.title as NSString
            let lineHeight = ceil(title.lineHeight)
            if chapter.isVolume {
                let size = label.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                              options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
                return max(44, ceil(size.height))
            }
            let wraps = label.size(withAttributes: attributes).width > width || chapter.title.contains("\n")
            let font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: tableView.traitCollection)
            let statusHeight = parent.allDownloaded || parent.cached.contains(chapter.url)
                ? max(ceil(font.lineHeight), ceil(UIFont.systemFont(ofSize: 12).lineHeight))
                : ceil(font.lineHeight)
            // Match BookChapterStatusRow's spacing, minimum content height and vertical padding.
            return max(38, lineHeight * (wraps ? 2 : 1) + 6 + statusHeight) + 16
        }

        func configure(_ cell: ChapterCell, at index: IndexPath) {
            let chapter = parent.position.chapters[index.row]
            let highlight = chapter.id == parent.position.currentID ? ReadingTheme.accent.opacity(0.08) : .clear
            let content = parent.row(chapter)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(highlight)
            cell.backgroundColor = .clear
            if #available(iOS 16, *) {
                cell.contentConfiguration = UIHostingConfiguration { content }
                    .margins(.all, 0)
                    .minSize(width: 0, height: 44)
            } else {
                cell.host(content)
            }
        }
    }

    final class ChapterTable: UITableView {
        var afterLayout: (() -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.height > 0, let afterLayout else { return }
            self.afterLayout = nil
            DispatchQueue.main.async(execute: afterLayout)
        }
    }

    final class ChapterCell: UITableViewCell {
        private var hosted: UIHostingController<AnyView>?

        func host(_ content: some View) {
            if let hosted {
                hosted.rootView = AnyView(content)
                hosted.view.invalidateIntrinsicContentSize()
                return
            }
            let hosted = UIHostingController(rootView: AnyView(content))
            hosted.view.backgroundColor = .clear
            hosted.view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(hosted.view)
            NSLayoutConstraint.activate([
                hosted.view.topAnchor.constraint(equalTo: contentView.topAnchor),
                hosted.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                hosted.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hosted.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
            ])
            self.hosted = hosted
        }
    }
}
