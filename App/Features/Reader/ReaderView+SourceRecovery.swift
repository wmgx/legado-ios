import Network
import SwiftUI

extension ReaderView {
    private static var undoneAutomaticSwitches = Set<String>()

    var chapterFailure: String? {
        if let error = model.currentChapterError { return error }
        guard !isStylePreview, model.hasLoadedCurrentChapter, !model.isLoading,
              model.source != nil, model.currentChapter?.isVolume == false,
              BookSourceSwitchService.isUnusableChapter(model.content) else { return nil }
        return "当前书源返回的正文过短或包含防盗提示。"
    }

    func sourceRecoveryNotice<Content: View>(_ content: Content) -> some View {
        content
        .overlay(alignment: .top) {
            if let notice = sourceSwitchNotice {
                HStack(spacing: 10) {
                    Text("已切换到「\(notice.name)」").lineLimit(1).allowsHitTesting(false)
                    Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1, height: 14).allowsHitTesting(false)
                    Button("撤销") {
                        sourceSwitchNotice = nil
                        Task {
                            if await saveSourceSwitch(notice.original, source: notice.source, saveDirectory: true) {
                                Self.undoneAutomaticSwitches.insert(notice.original.book.name + "\n" + notice.original.book.author)
                                stopSpeechIfNeeded()
                                model.restoreChapterFailure(notice.error)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("reader.undoAutomaticSourceSwitch")
                }
                .font(.system(size: 14))
                .accessibilityElement(children: .contain)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background { Capsule().fill(Color(uiColor: .secondarySystemBackground)).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
        .task(id: sourceSwitchNotice?.id) {
            guard sourceSwitchNotice != nil else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { sourceSwitchNotice = nil }
        }
    }

    func sourceRecoverySheet<Content: View>(_ content: Content) -> some View {
        content
        .readingSelectionSheet(item: $sourceSwitchBook) { currentBook in
            ReadingNavigationStack {
                SourceSwitchView(book: currentBook, sources: sourceLibrary.sources) { report, source in
                    Task {
                        sourceLookup?.task.cancel()
                        sourceSwitchNotice = nil
                        _ = await saveSourceSwitch(report, source: source)
                    }
                }
            }
        }
    }

    var emptyChapterView: some View {
        VStack(spacing: 18) {
            Image(systemName: "text.page.slash").font(.largeTitle)
            Text(chapterFailure == nil ? "正文为空" : "本章加载失败").font(.title3.weight(.semibold))
            if otherSourcesFailed {
                Text("其他书源也没有找到这一章").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Text(chapterFailure ?? "本章暂无正文。")
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            readerRecoveryActions
            Button("打开阅读菜单") { showsReaderMenu = true }
                .accessibilityIdentifier("reader.failureMenu")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(foregroundColor)
    }

    func sourceLookupView(checked: Int, total: Int) -> some View {
        VStack(spacing: 0) {
            ProgressView().controlSize(.regular)
            Text("当前书源获取失败，正在其他书源中查找…")
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineLimit(2).padding(.top, 12)
            Text("已检查 \(checked) / \(total) 个书源")
                .font(.system(size: 13)).foregroundStyle(.tertiary).padding(.top, 8)
            Button("取消") { sourceLookup?.task.cancel() }
                .buttonStyle(.bordered).padding(.top, 20)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            backgroundColor
                .contentShape(Rectangle())
                .onTapGesture { showsReaderMenu.toggle() }
        }
    }

    var readerRecoveryActions: some View {
        HStack(spacing: 16) {
            Button {
                Task {
                    otherSourcesFailed = false
                    if pageAnimation == 3, model.scrollChapters.contains(where: { $0.id == model.currentIndex }) {
                        await model.retryContinuousChapter(index: model.currentIndex, rules: model.usesReplaceRules ? replaceRules.rules : [])
                    } else {
                        await model.load(rules: model.usesReplaceRules ? replaceRules.rules : [], forceRefresh: true)
                    }
                    _ = await recoverCurrentChapter()
                }
            } label: {
                Label(model.scrollRetries.contains(model.currentIndex) ? "重试中…" : "重试", systemImage: "arrow.clockwise")
            }
            .disabled(model.isLoading || model.scrollRetries.contains(model.currentIndex))
            .accessibilityIdentifier("reader.retryChapter")
            if model.canEditContent {
                Button(action: openSourceSwitch) {
                    Label("手动换源", systemImage: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("reader.failureChangeSource")
            }
        }
        .readingSecondaryButtonStyle()
    }

    private func saveSourceSwitch(
        _ report: BookSourceSwitchReport, source: BookSource, saveDirectory: Bool = false,
        chapter: (generation: Int, index: Int)? = nil
    ) async -> Bool {
        guard !applyingSourceSwitch else { return false }
        applyingSourceSwitch = true
        defer { applyingSourceSwitch = false }
        await progressSaveTask?.value
        if saveDirectory {
            do { try await BookSourceSwitchService().saveDirectory(for: report) }
            catch { return false }
        }
        guard !Task.isCancelled, chapter.map({ $0.generation == model.chapterLoadGeneration && $0.index == model.currentIndex }) ?? true else { return false }
        let previous = book
        guard await library.replace(oldBookURL: previous.bookUrl, with: report.book, preservesSourceData: saveDirectory) else { return false }
        // 预存目录与手动换源一致，书架条目存在后才能写入 SQLite。
        try? await AppBookChapterRepository.live().save(report.chapters, bookURL: report.book.bookUrl)
        await activity.endReading(previous)
        pendingChapter = nil
        spreadStarts = [:]
        previousSpreads = [:]
        if chapter != nil {
            await model.applyVerifiedSourceSwitch(report, source: source, rules: replaceRules.rules)
        } else {
            model.applySourceSwitch(report, source: source)
        }
        readerPosition = report.book.durChapterPos
        readerJumpPosition = nil
        readerPageRanges = []
        readerRenderRevision &+= 1
        activity.beginReading(report.book)
        return true
    }

    func recoverCurrentChapter(position: Int? = nil) async -> Bool {
        guard !isStylePreview, book.origin != "local", autoSwitchSourceOnFailure, !Task.isCancelled,
              sourceLookup?.index != model.currentIndex || sourceLookup?.generation != model.chapterLoadGeneration,
              sourceSwitchBook == nil,
              let source = model.source, let chapter = model.currentChapter, !chapter.isVolume,
              !chapter.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let error = chapterFailure, !error.hasPrefix("URL 无法解析："),
              !Self.undoneAutomaticSwitches.contains(book.name + "\n" + book.author) else { return false }
        let generation = model.chapterLoadGeneration
        let index = model.currentIndex
        let monitor = NWPathMonitor()
        let (paths, pathUpdates) = AsyncStream.makeStream(of: Bool.self)
        monitor.pathUpdateHandler = { pathUpdates.yield($0.status == .satisfied) }
        monitor.start(queue: .global(qos: .utility))
        var pathIterator = paths.makeAsyncIterator()
        let online = await pathIterator.next()
        monitor.cancel()
        pathUpdates.finish()
        guard online == true, generation == model.chapterLoadGeneration, index == model.currentIndex,
              !Task.isCancelled, sourceSwitchBook == nil,
              sourceLookup?.generation != generation || sourceLookup?.index != index else { return false }

        let current = model.bookForSourceSwitch(position: position ?? readerPosition)
        let original = BookSourceSwitchReport(book: current, chapters: model.chapters, exactChapterMatch: true)
        let previousLength = model.content.utf16.count
        let sources = sourceLibrary.sources
        let service = BookSourceSwitchService(chapterRepository: AppBookChapterRepository.live())
        let lookupID = UUID()
        let lookup = Task {
            await service.firstAvailableSource(for: current, sources: sources, requiresMatchingChapter: true) { checked, total in
                await MainActor.run {
                    if generation == model.chapterLoadGeneration, index == model.currentIndex, sourceLookup?.id == lookupID {
                        sourceLookupProgress = (checked, total)
                    }
                }
            }
        }
        sourceLookup?.task.cancel()
        sourceLookup = (lookupID, generation, index, lookup)
        let result = await withTaskCancellationHandler {
            await lookup.value
        } onCancel: {
            lookup.cancel()
        }
        guard sourceLookup?.id == lookupID else { return false }
        defer {
            if sourceLookup?.id == lookupID {
                sourceLookup = nil
                sourceLookupProgress = nil
            }
        }
        guard !Task.isCancelled, !lookup.isCancelled, generation == model.chapterLoadGeneration, index == model.currentIndex else { return false }
        guard var result else {
            otherSourcesFailed = true
            return false
        }
        let lastPosition = max((result.report.verifiedContent?.content.utf16.count ?? 1) - 1, 0)
        let originalPosition = current.durChapterPos
        let mappedPosition = previousLength > originalPosition
            ? Int(Double(originalPosition) / Double(previousLength) * Double(lastPosition))
            : min(originalPosition, lastPosition)
        result.report.book.durChapterPos = resumesSpeechAfterChapterLoad ? 0 : mappedPosition
        guard await saveSourceSwitch(result.report, source: result.source, saveDirectory: true, chapter: (generation, index)) else {
            if generation == model.chapterLoadGeneration { otherSourcesFailed = true }
            return false
        }
        sourceSwitchNotice = (UUID(), result.source.bookSourceName, original, source, error)
        return true
    }

    func openSourceSwitch() {
        sourceLookup?.task.cancel()
        stopSpeechIfNeeded()
        isAutoReading = false
        saveProgress(immediate: true)
        showsReaderMenu = false
        sourceSwitchBook = model.bookForSourceSwitch(position: readerPosition)
    }

    @ViewBuilder var sourceRecoveryErrorOverlay: some View {
        if let error = chapterFailure, sourceLookupProgress == nil, !showsReaderMenu,
           pageAnimation == 3 || !model.content.isEmpty {
            VStack(spacing: 10) {
                Text(model.content.isEmpty ? "本章加载失败" : "本章加载不完整").font(.subheadline.weight(.semibold))
                if otherSourcesFailed {
                    Text("其他书源也没有找到这一章").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Text(error).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                readerRecoveryActions
                Button("打开阅读菜单") { showsReaderMenu = true }
                    .accessibilityIdentifier("reader.failureMenu")
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .foregroundStyle(foregroundColor)
            .background(backgroundColor)
        }
    }
}
