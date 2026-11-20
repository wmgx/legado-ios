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
                              bookName: model.book.name, sourceURL: book.origin) { _ in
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
        stopSpeechIfNeeded()
        Task {
            await model.load(rules: replaceRules.rules, forceRefresh: true)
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

    var tableOfContentsDrawer: some View {
        GeometryReader { geometry in
            if showsTableOfContents {
                ZStack(alignment: .leading) {
                    Button { showsTableOfContents = false } label: {
                        Color.black.opacity(0.35).ignoresSafeArea()
                    }
                    .buttonStyle(.plain).accessibilityLabel("关闭目录")
                    tableOfContents
                        .frame(width: min(420, geometry.size.width * 0.88))
                        .frame(maxHeight: .infinity)
                        .background(Color(uiColor: .systemGroupedBackground))
                        .shadow(color: .black.opacity(0.2), radius: 16, x: 4)
                        .offset(x: tocDrag)
                        .simultaneousGesture(DragGesture(minimumDistance: 20)
                            .onChanged { value in
                                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                                tocDrag = min(value.translation.width, 0)
                            }
                            .onEnded { value in
                                if tocDrag < -70 || (tocDrag < 0 && value.predictedEndTranslation.width < -120) {
                                    showsTableOfContents = false
                                }
                                withAnimation(.easeOut(duration: 0.2)) { tocDrag = 0 }
                            })
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { showsTableOfContents = false }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("reader.toc.drawer")
                        .transition(.move(edge: .leading))
                }
            }
        }
    }

    var tableOfContents: some View {
        let read = readChapterTitles
        let cached = downloads.cachedURLs[book.bookUrl] ?? []
        let bookmarks = showsDrawerBookmarks ? activity.bookmarks(for: book) : []
        return ScrollViewReader { proxy in
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        HStack(alignment: .firstTextBaseline, spacing: 20) {
                            contentsTab("目录", identifier: "reader.contents.tab.toc", bookmarks: false)
                            contentsTab("书签", identifier: "reader.contents.tab.bookmarks", bookmarks: true)
                        }
                        Spacer()
                        Button { showsTableOfContents = false } label: {
                            Image(systemName: "xmark").frame(width: 36, height: 36)
                        }.accessibilityLabel("关闭")
                    }
                    HStack {
                        Text(book.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(showsDrawerBookmarks
                             ? (bookmarks.isEmpty ? "暂无书签" : "\(bookmarks.count) 个书签")
                             : "\(tocReadableChapterCount) 章").monospacedDigit()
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
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                        HStack(spacing: 4) {
                            Button {
                                tocSearch = ""; tocFilter = 0
                                if let chapter = model.currentChapter { proxy.scrollTo(chapter.id, anchor: .center) }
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
                            if book.origin != "local" {
                                Button { showsTableOfContents = false; showsDownloads = true } label: {
                                    Image(systemName: "arrow.down.circle").frame(width: 40, height: 40)
                                }.accessibilityLabel("下载章节")
                                    .disabled(!sourceLibrary.sources.contains(where: { $0.id == book.origin }))
                            }
                        }
                        .font(.subheadline)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
                Divider()
                if showsDrawerBookmarks {
                    drawerBookmarks(bookmarks)
                } else {
                    List(tocChapters) { chapter in
                        if chapter.isVolume {
                            Text(chapter.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                .id(chapter.id)
                        } else {
                            let isCurrent = chapter.id == model.currentChapter?.id
                            let isRead = read.contains(chapter.title)
                            let isDownloaded = book.origin == "local" || cached.contains(chapter.url)
                            Button {
                                guard let index = model.chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
                                stopSpeechIfNeeded()
                                saveProgress(immediate: true)
                                readerJumpPosition = nil
                                pendingChapter = nil
                                spreadStarts[index] = 0
                                previousSpreads[index] = nil
                                model.select(index: index)
                                readerPosition = 0
                                showsTableOfContents = false
                            } label: {
                                BookChapterStatusRow(chapter: chapter, isCurrent: isCurrent, isRead: isRead,
                                                     isDownloaded: isDownloaded, compactDownloadStatus: true)
                            }
                            .buttonStyle(.plain)
                            .id(chapter.id)
                            .accessibilityIdentifier(isCurrent ? "reader.toc.current" : "reader.toc.chapter.\(chapter.index)")
                            .listRowBackground(isCurrent ? ReadingTheme.accent.opacity(0.08) : Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
                        }
                    }
                    .listStyle(.plain).readingScrollContentBackgroundHidden()
                    .id(tocFilter)
                    .overlay {
                        if tocChapters.isEmpty { Text("没有符合条件的章节").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .readingScrollDismissesKeyboard()
                    .task(id: "\(model.currentChapter?.id ?? "")|\(tocDescending)|\(tocSearch.isEmpty)|\(model.chapters.count)") {
                        guard tocSearch.isEmpty, tocFilter == 0, let chapter = model.currentChapter else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(chapter.id, anchor: .center)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let progress = downloads.progress[book.bookUrl], progress.stage != .finished || !progress.failures.isEmpty {
                    BookDownloadProgressView(bookURL: book.bookUrl).padding(16).background(ReadingTheme.groupedCanvas)
                }
            }
            .foregroundStyle(.primary).tint(.primary)
            .background(ReadingTheme.canvas)
        }
    }

    private func contentsTab(_ title: String, identifier: String, bookmarks: Bool) -> some View {
        let isSelected = showsDrawerBookmarks == bookmarks
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { showsDrawerBookmarks = bookmarks }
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
                            readerPosition = paragraph.id
                            readerJumpPosition = nil
                            DispatchQueue.main.async { readerJumpPosition = paragraph.id }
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

    var tocChapters: [BookChapter] {
        let read = readChapterTitles
        let cached = downloads.cachedURLs[book.bookUrl] ?? []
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
        showsTableOfContents = false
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
            DispatchQueue.main.async { readerJumpPosition = point.position }
        } else {
            spreadStarts[point.chapter] = point.position
            previousSpreads[point.chapter] = nil
            model.select(index: point.chapter, position: point.position)
            readerPosition = point.position
            readerJumpPosition = nil
        }
    }
}
