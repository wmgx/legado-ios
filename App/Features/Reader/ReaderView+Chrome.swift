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
        VStack(alignment: .leading, spacing: 4) {
            if let error = speech.errorMessage {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                    Button("重试朗读") { readerPosition = speech.currentCharacterPosition; toggleSpeech() }
                }
            }
            if speech.errorMessage == nil, !followsSpeechPosition {
                if #available(iOS 16.0, *) {
                    ViewThatFits(in: .horizontal) {
                        speechControlRow(capsule: false)
                        speechControlRow(capsule: true)
                    }
                } else {
                    speechControlRow(capsule: true)
                }
            } else {
                speechControlRow(capsule: nil)
            }
        }
        .font(.subheadline)
        .buttonStyle(.plain)
    }

    private func speechControlRow(capsule iconOnly: Bool?) -> some View {
        HStack(spacing: 1) {
            if let iconOnly {
                speechPositionCapsule(iconOnly: iconOnly).fixedSize(horizontal: true, vertical: false)
            }
            speechRateButton
            sleepTimerButton
            Button { showsSpeechSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(minWidth: 52, maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("朗读设置")
        }
    }

    func speechPositionCapsule(iconOnly: Bool) -> some View {
        HStack(spacing: 0) {
            Button(action: returnToSpeechPosition) {
                speechPositionLabel("原进度", icon: "arrow.uturn.backward", iconOnly: iconOnly)
            }
            .accessibilityLabel("回到朗读位置")
            .accessibilityIdentifier("reader.returnToSpeech")
            Rectangle().fill(readerChromeTint.opacity(0.2)).frame(width: 0.5, height: 16)
            Button {
                speakFromCurrentPage()
            } label: {
                speechPositionLabel("从本页听", icon: "headphones", iconOnly: iconOnly)
            }
            .accessibilityLabel("从本页听")
            .accessibilityIdentifier("reader.speechFromPage")
        }
        .font(.caption)
        .background { Capsule().fill(readerChromeTint.opacity(0.08)).padding(.vertical, 5) }
    }

    var showsSpeechPositionOverlay: Bool {
        (speech.isSpeaking || speech.isPaused) && !followsSpeechPosition && speech.errorMessage == nil
            && !showsReaderMenu && !showsTableOfContents && !showsStyleControls && !showsSpeechSettings
    }

    var floatingSpeechPositionCapsule: some View {
        HStack(spacing: 0) {
            floatingSpeechPositionButton("原进度", icon: "arrow.uturn.backward", action: returnToSpeechPosition)
                .accessibilityLabel("回到朗读位置")
                .accessibilityIdentifier("reader.returnToSpeech")
            Rectangle().fill(foregroundColor.opacity(0.12)).frame(width: 0.5, height: 14)
            floatingSpeechPositionButton("从本页听", icon: "headphones", action: speakFromCurrentPage)
                .accessibilityIdentifier("reader.speechFromPage")
        }
        .buttonStyle(.plain)
        .background {
            Capsule().fill(backgroundColor)
                .overlay { Capsule().fill(foregroundColor.opacity(0.08)) }
                .overlay { Capsule().strokeBorder(foregroundColor.opacity(0.12), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
        .fixedSize()
        .transition(.asymmetric(insertion: .offset(y: 6).combined(with: .opacity),
                                removal: .offset(y: -6).combined(with: .opacity)))
    }

    private func floatingSpeechPositionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 13))
                Text(title).font(.system(size: 14))
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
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
        detachSpeechPosition()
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

struct SpeechMenuHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension ReaderView {
    @ViewBuilder var readerPlaybackNotice: some View {
        if !pausesAutoReading && !showsAutoReadControls && !showsDownloads && sourceSwitchBook == nil {
            if let error = speech.errorMessage {
                HStack {
                    Text(error).lineLimit(2)
                    Button("重试朗读") {
                        startParagraphSpeech(chapter: model.currentIndex, position: readerPosition)
                    }
                    .fixedSize()
                }
                .foregroundStyle(.primary)
                .font(.caption)
                .padding(12)
                .background(ReadingTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12).padding(.bottom, readerFloatingBottomInset)
                .accessibilityIdentifier("reader.speechError")
            } else if isAutoReading {
                Button {
                    showsAutoReadControls = true
                } label: {
                    Label("自动阅读中", systemImage: "play.fill")
                        .font(.footnote)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(ReadingTheme.canvas, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.leading, 12).padding(.bottom, readerFloatingBottomInset)
                .accessibilityIdentifier("reader.autoReadingStatus")
            }
        }
    }

    private var showsSpeechMiniPlayer: Bool {
        (speech.isSpeaking || speech.isPaused || speech.isBuffering)
            && !showsTableOfContents && !showsStyleControls && !showsSpeechSettings && !showsBookmarks
            && !showsDownloads && !showsContentSearch && !showsReplaceRules && !showsContentEditor
            && sourceSwitchBook == nil && illustrationChapter == nil && selectionRule == nil
            && !showsCustomSpeechTimer && !showsSpeechRate && !showsSpeechTimer
            && !showsClickActionSettings && !showsBackgroundPicker && !showsFontImporter
    }

    var speechMiniPlayerOverlay: some View {
        GeometryReader { geometry in
            if showsSpeechMiniPlayer {
                let size = geometry.size
                let halfWidth = (156 + max(8, speechMiniTimerWidth)) / 2
                let readerWidth = readerUsesFacingPages(in: size) ? size.width : min(size.width, readingColumnMaxWidth)
                let sideInset = (size.width - readerWidth) / 2
                let nearEdge = sideInset + halfWidth + 12
                let farEdge = max(nearEdge, size.width - nearEdge)
                let top = min(56, size.height / 2)
                let floatingControlHeight: CGFloat = showsSpeechPositionOverlay
                    || (returnPoint != nil && !showsReaderMenu) ? 36 + 8 : 0
                let bottomClearance = showsReaderMenu ? speechMenuHeight + 40
                    : readerFloatingBottomInset + floatingControlHeight + 28
                let bottom = max(size.height - bottomClearance, top)
                let x = speechPlayerTrailing ? farEdge : nearEdge
                let y: CGFloat = speechPlayerHeight < 0 ? size.height - 148 : size.height * CGFloat(speechPlayerHeight)
                let restingY = min(max(y, top), bottom)
                speechMiniPlayer
                    .position(x: min(max(x + miniPlayerDrag.width, nearEdge - 12), farEdge + 12),
                              y: min(max(restingY + miniPlayerDrag.height, top), bottom))
                    .highPriorityGesture(DragGesture(minimumDistance: 4)
                        .onChanged { miniPlayerDrag = $0.translation }
                        .onEnded { value in
                            let finalY = min(max(restingY + value.translation.height, top), bottom)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                speechPlayerTrailing = x + value.translation.width > size.width / 2
                                speechPlayerHeight = finalY / max(size.height, 1)
                                miniPlayerDrag = .zero
                            }
                        })
                    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: bottom)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showsSpeechMiniPlayer)
    }

    private var speechMiniTimerWidth: CGFloat {
        guard speechTimer != nil else { return 0 }
        let font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        return ceil((speechTimerLabel as NSString).size(withAttributes: [.font: font]).width) + 16
    }

    private var speechMiniPlayer: some View {
        let ink = Color(uiColor: isAppDark ? .white : .black)
        let progress = min(max(Double(speech.currentCharacterPosition) / Double(max(speechChapterText.utf16.count, 1)), 0), 1)
        return HStack(spacing: 0) {
            Button { showsReaderMenu = true } label: {
                if let cover = book.customCoverUrl ?? book.coverUrl, !cover.isEmpty {
                    BookCoverArtwork(title: book.name, author: book.author, remoteURL: cover, width: 44, height: 44)
                        .clipShape(Circle())
                } else {
                    Text(String(book.name.prefix(1)))
                        .font(.headline).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.accentColor, in: Circle())
                }
            }
            .accessibilityLabel("打开朗读控制")
            .padding(.trailing, 12)
            Button { handleTapAction(13) } label: {
                ZStack {
                    Circle().strokeBorder(ink.opacity(0.15), lineWidth: 2)
                    if speech.isBuffering {
                        TimelineView(.animation) { context in
                            Circle().trim(from: 0, to: 0.24)
                                .stroke(ink.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .padding(1)
                                .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                        }
                    } else {
                        Circle().trim(from: 0, to: progress)
                            .stroke(ink.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .padding(1)
                            .rotationEffect(.degrees(-90))
                    }
                    Image(systemName: speech.isPaused ? "play.fill" : "pause.fill").font(.system(size: 16))
                }
                .frame(width: 40, height: 40)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(speech.isPaused ? "继续朗读" : "暂停朗读")
            .accessibilityIdentifier("reader.speechPause")
            .accessibilityValue(String(format: "本章 %.1f%%", progress * 100))
            if speechTimer != nil {
                Text(speechTimerLabel)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(width: speechMiniTimerWidth)
                    .accessibilityLabel("定时关闭剩余时间")
                    .accessibilityValue(speechTimerLabel)
                    .accessibilityIdentifier("reader.speechMiniTimer")
            } else {
                Spacer(minLength: 8).frame(width: 8)
            }
            Button { stopSpeechIfNeeded() } label: {
                Image(systemName: "xmark").font(.system(size: 15))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("结束朗读")
            .accessibilityIdentifier("reader.speechStop")
        }
        .foregroundStyle(ink)
        .buttonStyle(.plain)
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: 56)
        .background((isAppDark ? Color(uiColor: UIColor.secondarySystemBackground.resolvedColor(with: .init(userInterfaceStyle: .dark))) : .white), in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 10, y: 2)
        .contentShape(Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.speechMiniPlayer")
    }
}
