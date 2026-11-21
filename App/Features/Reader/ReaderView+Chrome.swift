import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 阅读页顶部 / 底部菜单栏、更多菜单与朗读控制条
extension ReaderView {
    var readerTopChrome: some View {
        let progress = bookProgress
        let progressText = progress.formatted(.percent.precision(.fractionLength(progress > 0 && progress < 0.005 ? 1 : 0)))
        return HStack(spacing: 4) {
            readerChromeIconButton("chevron.backward", label: "返回") { dismiss() }
            VStack(alignment: .leading, spacing: 3) {
                Text(book.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(model.title).lineLimit(1)
                    if model.loadedFromCache {
                        Image(systemName: "arrow.down.circle")
                            .accessibilityLabel("已缓存")
                    }
                    Spacer(minLength: 4)
                    Text("全书 \(progressText)")
                        .monospacedDigit().fixedSize()
                        .accessibilityLabel("全书进度")
                        .accessibilityValue(progressText)
                        .accessibilityIdentifier("reader.bookProgress")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            readerChromeIconButton(bookmarkSaved ? "bookmark.fill" : "bookmark", label: "书签") {
                addBookmark()
            }
            .accessibilityValue(bookmarkSaved ? "已添加" : "添加当前位置")
            .disabled(isSavingBookmark)
            readerMoreMenu
        }
        .foregroundStyle(readerChromeTint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background { readerChromeBackground.ignoresSafeArea(edges: .top) }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(height: 0.5)
        }
    }

    var readerMoreMenu: some View {
        Menu {
            if returnPoint != nil {
                Button("回到刚才", systemImage: "arrow.uturn.backward", action: returnToPreviousPosition)
            }
            Button("搜索正文", systemImage: "magnifyingglass") {
                showsReaderMenu = false
                showsContentSearch = true
            }
            if book.origin == "local", URL(string: book.bookUrl)?.pathExtension.lowercased() == "epub" {
                Button("本章插图", systemImage: "photo.on.rectangle") {
                    showsReaderMenu = false
                    illustrationChapter = model.currentChapter
                }
            }
            Button("书签列表", systemImage: "bookmark") {
                showsReaderMenu = false
                showsBookmarks = true
            }
            Button(showsParagraphPlayback ? "收起段落播放按钮" : "选段朗读", systemImage: "text.badge.waveform") {
                showsParagraphPlayback.toggle()
                showsReaderMenu = false
            }
            Button("自动阅读", systemImage: "play") {
                showsReaderMenu = false
                showsAutoReadControls = true
            }
            Button("编辑本章正文", systemImage: "square.and.pencil") {
                editedContent = model.content
                contentEditError = nil
                showsContentEditor = true
            }.disabled(!model.canEditContent || model.content.isEmpty)
            Button("重新获取本章", systemImage: "arrow.clockwise") { refreshCurrentChapter() }
                .disabled(model.isLoading || !model.canEditContent)
            Divider()
            Button(isAppDark ? "切换为日间" : "切换为夜间", systemImage: isAppDark ? "sun.max" : "moon") {
                themeMode = isAppDark ? "1" : "2"
            }
            .disabled(themeMode == "3")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 20, weight: .regular))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
    }

    var readerBottomChrome: some View {
        VStack(spacing: 12) {
            if speech.isSpeaking || speech.isPaused || speech.errorMessage != nil || chapterScrub?.resumeSpeechPaused != nil {
                speechPlaybackControls.disabled(chapterScrub != nil)
            }
            readerChapterControls
            Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(height: 0.5)
            LazyVGrid(columns: readerToolbarColumns, spacing: 12) {
                readerChromeAction("list.bullet", "目录") {
                    openTableOfContents()
                }
                if model.canEditContent {
                    readerChromeAction("arrow.triangle.2.circlepath", "换源", action: openSourceSwitch)
                    .accessibilityIdentifier("reader.changeSource")
                    .accessibilityValue(book.originName)
                }
                readerChromeAction("headphones", "朗读", isActive: speech.isSpeaking, isLoading: loadingReaderSpeech) {
                    guard !loadingReaderSpeech else { return }
                    loadingReaderSpeech = true
                    let generation = speechStartGeneration
                    Task {
                        defer { loadingReaderSpeech = false }
                        await loadHTTPEngines()
                        guard generation == speechStartGeneration else { return }
                        handleTapAction(13)
                    }
                }
                readerChromeAction("gearshape", "设置") {
                    showsReaderMenu = false
                    showsStyleControls = true
                }
            }
        }
        .foregroundStyle(readerChromeTint)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background { readerChromeBackground.ignoresSafeArea(edges: .bottom) }
        .overlay(alignment: .top) {
            Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(height: 0.5)
        }
    }

    var speechPlaybackControls: some View {
        HStack(spacing: 1) {
            if let error = speech.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                Button("重试朗读") { readerPosition = speech.currentCharacterPosition; toggleSpeech() }
            } else {
                Button { handleTapAction(13) } label: {
                    Group {
                        if speech.isBuffering { ProgressView() }
                        else { Image(systemName: speech.isPaused ? "play.fill" : "pause.fill") }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(speech.isPaused ? "继续朗读" : "暂停朗读")
                .accessibilityIdentifier("reader.speechPause")
                .accessibilityValue(speech.isBuffering ? "正在准备音频" : String(format: "本章 %.1f%%", Double(speech.currentCharacterPosition) / Double(max(model.content.utf16.count, 1)) * 100))
            }
            Spacer(minLength: 0)
            if speech.errorMessage == nil, !followsSpeechPosition {
                if #available(iOS 16.0, *) {
                    ViewThatFits(in: .horizontal) {
                        speechPositionCapsule(iconOnly: false).fixedSize(horizontal: true, vertical: false)
                        speechPositionCapsule(iconOnly: true)
                    }
                } else {
                    speechPositionCapsule(iconOnly: true)
                }
            }
            speechRateButton
            sleepTimerButton
            Button { showsSpeechSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("朗读设置")
            readerChromeIconButton("xmark", label: "结束朗读") { stopSpeechIfNeeded() }
                .accessibilityIdentifier("reader.speechStop")
        }
        .font(.subheadline)
        .buttonStyle(.plain)
    }

    func speechPositionCapsule(iconOnly: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                followsSpeechPosition = true
                readerPosition = speech.currentCharacterPosition
                readerJumpPosition = nil
                DispatchQueue.main.async { readerJumpPosition = speech.currentCharacterPosition }
                showsReaderMenu = false
            } label: {
                speechPositionLabel("原进度", icon: "arrow.uturn.backward", iconOnly: iconOnly)
            }
            .accessibilityLabel("回到朗读位置")
            .accessibilityIdentifier("reader.returnToSpeech")
            Rectangle().fill(readerChromeTint.opacity(0.2)).frame(width: 0.5, height: 16)
            Button {
                startParagraphSpeech(chapter: model.currentIndex, position: readerPosition)
            } label: {
                speechPositionLabel("从本页听", icon: "headphones", iconOnly: iconOnly)
            }
            .accessibilityLabel("从本页听")
            .accessibilityIdentifier("reader.speechFromPage")
        }
        .font(.caption)
        .background { Capsule().fill(readerChromeTint.opacity(0.08)).padding(.vertical, 5) }
    }

    @ViewBuilder
    func speechPositionLabel(_ title: String, icon: String, iconOnly: Bool) -> some View {
        if iconOnly {
            Image(systemName: icon).frame(width: 44, height: 44).contentShape(Rectangle())
        } else {
            Label(title, systemImage: icon)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
        }
    }

    var readerToolbarColumns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? (model.canEditContent ? 3 : 2) : (model.canEditContent ? 4 : 3)
        return Array(repeating: GridItem(.flexible(), spacing: 0), count: count)
    }

    var readerChapterControls: some View {
        HStack(spacing: 16) {
            readerChromeIconButton("chevron.left", label: "上一章") { moveChapter(-1) }
                .disabled(!model.canGoPrevious)
                .opacity(model.canGoPrevious ? 1 : 0.25)
            VStack(spacing: 8) {
                HStack {
                    let chapterCount = model.chapters.filter { !$0.isVolume }.count
                    let chapterNumber = model.chapters.prefix(model.currentIndex + 1).filter { !$0.isVolume }.count
                    if #available(iOS 16.0, *) {
                        ViewThatFits(in: .horizontal) {
                            Text("第 \(chapterNumber) 章 / 共 \(chapterCount) 章").fixedSize()
                            Text("\(chapterNumber) / \(chapterCount) 章").fixedSize()
                        }
                    } else {
                        Text("\(chapterNumber) / \(chapterCount) 章").fixedSize()
                    }
                    Spacer(minLength: 8)
                    Text("本章 \((chapterScrub?.fraction ?? chapterReadingProgress).formatted(.percent.precision(.fractionLength(0))))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Slider(value: chapterProgressBinding, in: 0...1, onEditingChanged: { editChapterProgress($0) })
                    .tint(readerChromeTint)
                    .disabled(model.content.isEmpty)
                    .accessibilityLabel("本章进度")
                    .accessibilityValue((chapterScrub?.fraction ?? chapterReadingProgress).formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityIdentifier("reader.chapterProgress")
            }
            readerChromeIconButton("chevron.right", label: "下一章") { moveChapter(1) }
                .disabled(!model.canGoNext)
                .opacity(model.canGoNext ? 1 : 0.25)
        }
    }

    func readerChromeIconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .regular))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    func readerChromeAction(_ icon: String, _ title: String, isActive: Bool = false, isLoading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Group {
                    if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: min(toolbarIconSize, 28), weight: .regular))
                    }
                }
                .frame(height: 28)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(isActive ? Color.primary : .secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityLabel(title)
    }

    var readerBrightnessBinding: Binding<Double> {
        Binding(
            get: { followsSystemBrightness ? Double(UIScreen.main.brightness) : readerBrightness },
            set: { value in
                if followsSystemBrightness { brightnessBeforeReading = Double(UIScreen.main.brightness) }
                followsSystemBrightness = false
                readerBrightness = value
                storedReaderBrightness = value
                UIScreen.main.brightness = CGFloat(value)
            }
        )
    }

    func moveChapter(_ direction: Int) {
        pendingChapter = nil
        stopSpeechIfNeeded()
        if pageAnimation != 3 {
            advanceToPreparedPagedChapter(direction, position: 0)
            return
        }
        saveProgress(immediate: true)
        readerJumpPosition = nil
        if direction < 0 { model.goPrevious() } else { model.goNext() }
        readerPosition = model.requestedPosition
    }

    func advanceToPreparedPagedChapter(_ direction: Int, position: Int? = nil) {
        guard (direction < 0 ? model.canGoPrevious : model.canGoNext) else { pendingChapter = nil; return }
        let ready = direction < 0 ? model.isPreviousWindowReady : model.isContinuationWindowReady
        guard ready else {
            pendingChapter = ChapterNavigation(direction: direction, position: position, generation: model.chapterLoadGeneration)
            return
        }
        pendingChapter = nil
        saveProgress(immediate: true)
        readerJumpPosition = nil
        if direction < 0 { model.goPrevious(position: position ?? Int.max) }
        else { model.goNext(position: position ?? 0) }
        if model.requestedPosition != Int.max {
            spreadStarts[model.currentIndex] = model.requestedPosition
            previousSpreads[model.currentIndex] = nil
        }
        readerPosition = min(model.requestedPosition, max(model.content.utf16.count - 1, 0))
    }

    func requestNextChapter() {
        if pageAnimation == 3 {
            guard model.canGoNext else { isAutoReading = false; return }
            Task { await model.extendContinuousReading(direction: 1, rules: model.usesReplaceRules ? replaceRules.rules : []) }
            return
        }
        guard model.canGoNext, model.hasContinuationWindow else {
            isAutoReading = false
            return
        }
        if model.isContinuationWindowReady {
            pendingChapter = nil
            readerRenderRevision &+= 1
        } else {
            pendingChapter = ChapterNavigation(direction: 1, position: nil, generation: model.chapterLoadGeneration)
        }
    }

    func requestPreviousChapter() {
        guard model.canGoPrevious, model.hasPreviousWindow else { return }
        if model.isPreviousWindowReady {
            advanceToPreparedPreviousChapter()
        } else {
            pendingChapter = ChapterNavigation(direction: -1, position: nil, generation: model.chapterLoadGeneration)
        }
    }

    func advanceToPreparedPreviousChapter() {
        guard model.canGoPrevious, model.hasPreviousWindow, model.isPreviousWindowReady else { return }
        pendingChapter = nil
        saveProgress(immediate: true)
        readerJumpPosition = nil
        let position = max(model.previousContent.utf16.count - 1, 0)
        readerPosition = position
        model.promotePrevious(position: position)
    }

    func startAutoReading() {
        stopSpeechIfNeeded()
        showsReaderMenu = false
        isAutoReading = true
        showsAutoReadControls = false
    }

    func updateIdleTimer() {
        guard !isStylePreview else { return }
        UIApplication.shared.isIdleTimerDisabled = keepScreenOn || isAutoReading
            || (readAloudWakeLock && speech.isSpeaking)
    }

    func pageDidChange() {
        guard !isStylePreview, chapterScrub == nil else { return }
        saveProgress()
        guard enableReadRecord else { return }
        Task { await activity.checkpoint(book) }
    }
}
