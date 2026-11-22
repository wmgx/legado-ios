import SwiftUI
import UIKit

extension ReaderView {
    var textReaderBody: some View {
        let screen = ReaderScreenState(self)
        let canvas = readerCanvas
            .modifier(ReaderNavigationChrome(screen: screen))
            .modifier(ReaderLifecycle(screen: screen))
            .modifier(ReaderFloatingChrome(screen: screen))
            .modifier(ReaderSelectionPanels(screen: screen))
        return sourceRecoverySheet(AnyView(canvas))
            .modifier(ReaderDocumentPanels(screen: screen))
            .modifier(ReaderChapterEvents(screen: screen))
            .modifier(ReaderSpeechEvents(screen: screen))
            .modifier(ReaderScreenEvents(screen: screen))
            .modifier(ReaderSpeechPanels(screen: screen))
            .modifier(ReaderInteractionLayer(reader: self))
            .environment(\.colorScheme, resolvedStyle.isDark ? .dark : .light)
            .task(id: night.mode) {
                while night.mode != .manual, !Task.isCancelled {
                    night.clock = Date()
                    let seconds = Calendar.current.component(.second, from: night.clock)
                    try? await Task.sleep(nanoseconds: UInt64(night.mode == .system ? 1 : 60 - seconds) * 1_000_000_000)
                }
            }
            .onChange(of: scenePhase) { phase in if phase == .active { night.clock = Date() } }
    }

    fileprivate func readerNavigationChrome<Content: View>(_ content: Content) -> some View {
        sourceRecoveryNotice(content
        .readingTabBarHidden()
        .navigationBarBackButtonHidden(true)
        .background {
            ReaderInteractivePopEnabler()
                .frame(width: 0, height: 0)
        }
        .statusBarHidden(hideStatusBar)
        .readingHomeIndicatorHidden(hideHomeIndicator)
        .overlay(alignment: .top) {
            if readerMenuVisible && !(followsSpeechPosition && (speech.isSpeaking || speech.isPaused)) {
                readerTopChrome
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        )
    }

    fileprivate func readerLifecycle<Content: View>(_ content: Content) -> some View {
        content
        .animation(.easeOut(duration: 0.22), value: showsReaderMenu)
        .onAppear {
            if isStylePreview {
                backgroundImage = ReaderBackgroundStore.load().flatMap(ReaderPhotoBackground.init)
                return
            }
            activity.beginReading(book)
            model.resumePreloading()
            speech.onSeek = { seekSpeech(to: $0, paused: $1) }
            speech.onNextChapter = { moveSpeechToChapter(direction: 1) }
            speech.onPreviousChapter = { moveSpeechToChapter(direction: -1) }
            speech.onRemoteStop = { resetSpeechSessionUI() }
            UIDevice.current.isBatteryMonitoringEnabled = true
            brightnessBeforeReading = Double(UIScreen.main.brightness)
            if storedReaderBrightness >= 0.05 {
                followsSystemBrightness = false
                readerBrightness = storedReaderBrightness
                UIScreen.main.brightness = CGFloat(storedReaderBrightness)
            } else {
                readerBrightness = brightnessBeforeReading
            }
            backgroundImage = ReaderBackgroundStore.load().flatMap(ReaderPhotoBackground.init)
            ReaderScreenOrientation.apply(screenOrientation)
            Task { await loadHTTPEngines() }
            if ProcessInfo.processInfo.arguments.contains("-uiDemoBookmarks") {
                showsBookmarks = true
            }
            if ProcessInfo.processInfo.arguments.contains("-uiDemoReaderMenu") {
                showsReaderMenu = true
            }
            if ProcessInfo.processInfo.arguments.contains("-uiDemoReaderStyle") {
                DispatchQueue.main.async { showsStyleControls = true }
            }
        }
        .onDisappear {
            guard !isStylePreview else { return }
            pendingChapter = nil
            sourceLookup?.task.cancel()
            model.cancelPreloading()
            isAutoReading = false
            UIApplication.shared.isIdleTimerDisabled = false
            stopSpeechIfNeeded()
            saveProgress(immediate: true)
            ReaderScreenOrientation.restoreApplicationDefault()
            activity.cancelReading(book)
            UIDevice.current.isBatteryMonitoringEnabled = false
            if !followsSystemBrightness {
                UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
            }
            speech.onSeek = nil
            speech.onNextChapter = nil
            speech.onPreviousChapter = nil
            speech.onRemoteStop = nil
        }
    }

    var readerMenuVisible: Bool {
        showsReaderMenu && !showsStyleControls && !showsAutoReadControls && !showsTableOfContents
            && !showsBookmarks && !showsContentSearch && !showsContentEditor && !showsSpeechSettings
            && sourceSwitchBook == nil && illustrationChapter == nil
    }

    fileprivate func readerFloatingChrome<Content: View>(_ content: Content, showsMiniPlayer: Bool) -> some View {
        content
        .overlay(alignment: .bottom) {
            if readerMenuVisible {
                readerBottomChrome
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: SpeechMenuHeightKey.self, value: geometry.size.height)
                        }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onPreferenceChange(SpeechMenuHeightKey.self) { height in
            Task { @MainActor in speechMenuHeight = height }
        }
        .overlay(alignment: .bottom) {
            if showsSpeechPositionOverlay {
                floatingSpeechPositionCapsule.padding(.bottom, readerFloatingBottomInset)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showsSpeechPositionOverlay)
        .onPreferenceChange(ReaderFooterHeightKey.self) { height in
            Task { @MainActor in footerRowHeight = height }
        }
        .overlay {
            speechMiniPlayerOverlay(isVisible: showsMiniPlayer)
        }
        .overlay(alignment: .bottomLeading) { readerPlaybackNotice }
        .overlay(alignment: .bottomTrailing) {
            if !showsSpeechPositionOverlay, returnPoint != nil, !showsReaderMenu, !showsTableOfContents, !showsStyleControls {
                Button(action: returnToPreviousPosition) {
                    Label("回到刚才", systemImage: "arrow.uturn.backward")
                        .font(.footnote)
                        .padding(.horizontal, 12).frame(minHeight: 36)
                        .background(Capsule().fill(readerChromeBackground))
                        .overlay(Capsule().stroke(readerChromeTint.opacity(0.2), lineWidth: 0.5))
                        .foregroundStyle(readerChromeTint)
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 16)
                .padding(.bottom, readerFloatingBottomInset)
                .transition(.opacity)
                .accessibilityIdentifier("reader.returnPoint")
            }
        }
        .animation(.easeOut(duration: 0.2), value: returnPoint != nil)
        .task(id: returnPointGeneration) {
            guard returnPoint != nil else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            returnPoint = nil
        }
    }

    fileprivate func readerSelectionPanels<Content: View>(_ content: Content) -> some View {
        content
        .overlay(alignment: .bottom) {
            // 浮在正文上，不压缩正文区域，避免显示/隐藏时重新分页。
            if showsAutoReadControls && !showsStyleControls {
                ZStack(alignment: .bottom) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { showsAutoReadControls = false }
                        .accessibilityHidden(true)
                    autoReadControls
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsAutoReadControls)
        .overlay(alignment: .bottom) { if showsClickActionSettings { clickActionPanel } }
        .overlay { tableOfContentsDrawer }
        .readingSelectionSheet(isPresented: $showsDownloads) {
            if let source = sourceLibrary.sources.first(where: { $0.id == book.origin }) {
                BookDownloadView(book: book, chapters: model.chapters, source: source, startIndex: model.currentIndex)
            }
        }
        .readingSelectionSheet(isPresented: $showsBookmarks) {
            bookmarksSheet
        }
        .fullScreenCover(item: $illustrationChapter) { chapter in
            EPUBIllustrationsView(book: book, chapter: chapter)
        }
        .overlay {
            if showsStyleControls && !showsClickActionSettings { readerSettingsPanel }
        }
        .animation(.easeOut(duration: 0.22), value: showsStyleControls)
        .onChange(of: styleSection) { _ in endChapterPreview() }
        .onChange(of: showsMoreStyleControls) { shown in if !shown { endChapterPreview() } }
        .onChange(of: showsStyleControls) { shown in
            if !shown { endChapterPreview() }
            if !shown { activeSlider = nil; showsMoreStyleControls = false; quickFontAnchor = nil }
        }
        .onChange(of: showsAutoReadControls) { shown in
            if !shown { activeSlider = nil }
        }
        .readingSelectionSheet(isPresented: $showsContentSearch) {
            contentSearchSheet
        }
    }

    fileprivate func readerDocumentPanels<Content: View>(_ content: Content) -> some View {
        content
        .fullScreenCover(isPresented: $showsReplaceRules) {
            ReadingNavigationStack { ReplaceRuleManagementView() }
        }
        .overlay {
            ZStack {
                if showsSpeechSettings {
                    GeometryReader { geometry in
                        ZStack(alignment: .bottom) {
                            Color.clear.contentShape(Rectangle()).onTapGesture { showsSpeechSettings = false }
                                .accessibilityHidden(true)
                            ReaderChromePanel(background: readerChromeBackground) {
                                speechSettings
                            }
                            .frame(height: min(geometry.size.height * 0.68, 650))
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
            }
            .allowsHitTesting(showsSpeechSettings)
        }
        .animation(.easeOut(duration: 0.2), value: showsSpeechSettings)
        .fullScreenCover(isPresented: $showsContentEditor) { contentEditor }
        .fullScreenCover(item: $selectionRule, content: selectionRuleEditor)
    }

    fileprivate func readerChapterEvents<Content: View>(_ content: Content) -> some View {
        content
        .task(id: model.chapterLoadGeneration) {
            guard !isStylePreview else { return }
            otherSourcesFailed = false
            sourceLookupProgress = nil
            scrolledChapter = nil
            let needsInitialPosition = !model.hasLoadedCurrentChapter
            if let pending = model.progressSaveTask {
                let pendingGeneration = model.progressSaveGeneration
                await pending.value
                // A newer page callback may have scheduled another save while
                // this chapter task was waiting. Never erase that newer task's
                // handle, or a subsequent chapter transition could skip it.
                if model.progressSaveGeneration == pendingGeneration {
                    model.progressSaveTask = nil
                }
            }
            readerJumpPosition = nil
            speechFollowPosition = nil
            readerPageRanges = []
            if needsInitialPosition { readerPosition = model.requestedPosition }
            await model.load(rules: model.usesReplaceRules ? replaceRules.rules : [])
            guard !Task.isCancelled else { return }
            if needsInitialPosition {
                readerPosition = usesContinuousReader
                    ? continuousPosition(model.requestedPosition, content: model.content)
                    : min(model.requestedPosition, max(model.content.utf16.count - 1, 0))
            }
            if let error = chapterFailure, !isStylePreview {
                Toast.reportFailure("本章加载失败", category: "reader", subject: model.title, reason: error)
            }
            if needsInitialPosition || usesContinuousReader {
                if await recoverCurrentChapter(position: needsInitialPosition ? model.requestedPosition : readerPosition) { return }
            }
            guard !Task.isCancelled else { return }
            if let chapter = model.currentChapter, !model.content.isEmpty, chapterFailure == nil {
                visitedChapters.insert(chapter.title)
                await library.updateProgress(for: book, chapter: chapter, position: readerPosition)
            }
            if resumesSpeechAfterChapterLoad {
                resumesSpeechAfterChapterLoad = false
                if let error = chapterFailure {
                    stopSpeechIfNeeded()
                    speech.reportChapterFailure(error)
                } else if model.content.isEmpty {
                    stopSpeechIfNeeded()
                } else {
                    configureSpeech()
                    startConfiguredSpeech(startsPaused: speech.isPaused)
                }
            } else if followsSpeechPosition, speechChapterIndex == model.currentIndex, needsInitialPosition,
                      speech.isSpeaking || speech.isPaused {
                readerJumpPosition = speech.currentCharacterPosition
            }
        }
        .task(id: scrolledChapter) {
            guard scrolledChapter == model.currentIndex else { return }
            _ = await recoverCurrentChapter()
        }
        .task(id: "\(model.chapterLoadGeneration):\(usesContinuousReader):\(model.hasLoadedCurrentChapter):\(model.scrollRevision)") {
            guard model.hasLoadedCurrentChapter else { return }
            if usesContinuousReader {
                await model.prepareContinuousReading(rules: model.usesReplaceRules ? replaceRules.rules : [])
            } else {
                await model.loadAdjacentChapters(rules: model.usesReplaceRules ? replaceRules.rules : [])
            }
        }
        .onAppear { updateIdleTimer() }
        .onChange(of: model.chapterLoadGeneration) { generation in
            if chapterScrub?.generation != generation { chapterScrub = nil }
            if let request = pendingChapter, request.generation != generation { pendingChapter = nil }
        }
        .onChange(of: keepScreenOn) { _ in
            updateIdleTimer()
        }
        .onChange(of: adjacentReadiness) { _ in
            guard let request = pendingChapter else { return }
            guard request.generation == model.chapterLoadGeneration else { pendingChapter = nil; return }
            let ready = request.direction < 0 ? model.isPreviousWindowReady : model.isContinuationWindowReady
            guard ready else { return }
            pendingChapter = nil
            if !usesContinuousReader {
                advanceToPreparedPagedChapter(request.direction, position: request.position)
            } else if request.direction < 0 {
                advanceToPreparedPreviousChapter()
            } else {
                readerRenderRevision &+= 1
            }
        }
        .onChange(of: isAutoReading) { _ in
            updateIdleTimer()
        }
        .onChange(of: speech.isSpeaking) { _ in
            updateIdleTimer()
        }
    }

    fileprivate func readerSpeechEvents<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: speech.errorMessage) { error in
            if error != nil { resetSpeechSessionUI() }
        }
        .onChange(of: speech.completionCount) { _ in
            if readAloudByPage, !speechPageRanges.isEmpty {
                continueSpeechToNextPage(startsPaused: speech.isPaused)
            } else {
                continueSpeechToNextChapter()
            }
        }
        .onChange(of: speech.currentCharacterPosition) { position in
            guard followsSpeechPosition, speechChapterIndex == model.currentIndex, model.hasLoadedCurrentChapter,
                  speech.isSpeaking || speech.isPaused else { return }
            let position = min(max(position, 0), model.content.utf16.count)
            readerJumpPosition = nil
            speechFollowPosition = position
        }
        .onChange(of: speech.isPaused) { _ in updateSpeechTimer() }
        .onChange(of: chapterScrub != nil) { _ in updateSpeechTimer() }
        .onChange(of: effectiveSpeechRate) { speech.updateRate($0) }
        .onChange(of: systemTTSVoice) { _ in
            if selectedHTTPEngine == nil, model.book.readConfig?.ttsVoice == nil { restartSpeechAfterReaderLayoutChange() }
        }
        .onChange(of: appTTSEngine) { _ in
            if model.book.readConfig?.ttsEngine == nil { restartSpeechAfterReaderLayoutChange() }
        }
        .onChange(of: streamReadAloudAudio) { _ in restartSpeechAfterReaderLayoutChange() }
    }

    fileprivate func readerScreenEvents<Content: View>(_ content: Content) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: .legadoConfigurationChanged).receive(on: RunLoop.main)) { _ in
            Task { await loadHTTPEngines() }
            backgroundImage = ReaderBackgroundStore.load().flatMap(ReaderPhotoBackground.init)
        }
        .onChange(of: readAloudByPage) { _ in
            restartSpeechAfterReaderLayoutChange()
        }
        .onChange(of: readAloudWakeLock) { _ in
            updateIdleTimer()
        }
        .onChange(of: scenePhase) { phase in
            guard !isStylePreview else { return }
            if phase == .active {
                if !followsSystemBrightness {
                    UIScreen.main.brightness = CGFloat(readerBrightness)
                }
                activity.beginReading(book)
            } else {
                isAutoReading = false
                if !followsSystemBrightness {
                    UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
                }
                saveProgress(immediate: true)
                activity.cancelReading(book)
            }
        }
        .onChange(of: screenOrientation) { value in
            ReaderScreenOrientation.apply(value)
        }
        .onChange(of: themeMode == "3") { _ in
            isAutoReading = false
            readerJumpPosition = nil
            currentPage = 1
            totalPages = 1
        }
        .onChange(of: pageAnimation) { value in
            pendingChapter = nil
            isAutoReading = false
            saveProgress(immediate: true)
            readerJumpPosition = readerPosition
            currentPage = 1
            totalPages = 1
            UserDefaults.standard.set(value, forKey: "pageAnim")
            guard !isStylePreview else { return }
            let updatedBook = model.useGlobalPageAnimation()
            Task { await library.addOrUpdate(updatedBook) }
        }
    }

    fileprivate func readerSpeechPanels<Content: View>(_ content: Content) -> some View {
        content
        .overlay { speechTimerOverlay }
        .overlay { speechRateOverlay }
    }
}

// Each modifier shares one reference to the reader's installed state.
@MainActor
private final class ReaderScreenState {
    let reader: ReaderView
    let showsMiniPlayer: Bool

    init(_ reader: ReaderView) {
        self.reader = reader
        showsMiniPlayer = reader.showsSpeechMiniPlayer
    }
}

private struct ReaderNavigationChrome: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerNavigationChrome(content)
    }
}

private struct ReaderLifecycle: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerLifecycle(content)
    }
}

private struct ReaderFloatingChrome: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerFloatingChrome(content, showsMiniPlayer: screen.showsMiniPlayer)
    }
}

private struct ReaderSelectionPanels: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerSelectionPanels(content)
    }
}

private struct ReaderDocumentPanels: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerDocumentPanels(content)
    }
}

private struct ReaderChapterEvents: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerChapterEvents(content)
    }
}

private struct ReaderSpeechEvents: ViewModifier {
    @AppStorage("speechSkipsClutter") private var skipsClutter = true
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerSpeechEvents(content)
            .onChange(of: skipsClutter) { _ in screen.reader.restartSpeechAfterReaderLayoutChange(clearsPageRanges: false) }
    }
}

private struct ReaderScreenEvents: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerScreenEvents(content)
    }
}

private struct ReaderSpeechPanels: ViewModifier {
    let screen: ReaderScreenState

    func body(content: Content) -> some View {
        screen.reader.readerSpeechPanels(content)
    }
}
