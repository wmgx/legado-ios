@preconcurrency import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReaderView: View {
    var usesEPUBLayout = true
    var isStylePreview = false

    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.colorScheme) var appColorScheme
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @EnvironmentObject var library: BookLibraryModel
    @EnvironmentObject var sourceLibrary: SourceLibraryModel
    @EnvironmentObject var replaceRules: ReplaceRuleLibraryModel
    @EnvironmentObject var activity: ReadingActivityModel
    @StateObject var model: ReaderViewModel
    var book: Book { model.book }
    @State var sourceSwitchBook: Book?
    @StateObject var speech = ReaderSpeechController(publishesNowPlaying: true)
    @ObservedObject var downloads = BookDownloadModel.shared
    @State var showsDownloads = false
    @State var loadingReaderSpeech = false
    @State var tocFilter = 0
    @State var visitedChapters = Set<String>()
    @State var showsTableOfContents = false
    @State var tocOpening = UUID()
    @State var tocAnimationFinished = false
    @State var tocAcceptsRepeatTap = false
    @State var tocPrepared = false
    @State var tocPositioned: TOCPosition?
    @State var tocLocateRevision = 0
    @State var showsDrawerBookmarks = false
    @State var tocDrag: CGFloat = 0
    @State var showsBookmarks = false
    @State var illustrationChapter: BookChapter?
    @State var showsAutoReadControls = false
    @State var showsStyleControls = false
    @State var activeSlider: ReadingSliderPreview?
    @State var styleSection = 0
    @State var isAutoReading = false
    @State var showsReaderMenu = false
    @State var followsSystemBrightness = true
    @State var readerBrightness = Double(UIScreen.main.brightness)
    @State var brightnessBeforeReading = Double(UIScreen.main.brightness)
    @State var tocSearch = ""
    @State var tocDescending = false
    @State var showsContentSearch = false
    @State var showsReplaceRules = false
    @State var showsSpeechSettings = false
    @State var showsParagraphPlayback = false
    @State var followsSpeechPosition = true
    @State var showsClickActionSettings = false
    @State var showsContentEditor = false
    @State var selectionRule: ReplaceRule?
    @State var editedContent = ""
    @State var contentEditError: String?
    @State var backgroundImage: UIImage?
    @State var backgroundError: String?
    @State var showsBackgroundPicker = false
    @State var showsFontImporter = false
    @State var fontError: String?
    @State var editsParagraphIndent = false
    @State var readerJumpPosition: Int?
    @State var speechFollowPosition: Int?
    @State var contentSearchQuery = ""
    @State var readerPosition = 0
    @State var readerPageRanges: [NSRange] = []
    @State var speechPageIndex = 0
    @State var speechChapterIndex: Int?
    @State var speechChapterText = ""
    @State var speechPageRanges: [NSRange] = []
    @State var footerRowHeight: CGFloat = 0
    @State var miniPlayerDrag: CGSize = .zero
    @State var speechMenuHeight: CGFloat = 0
    @AppStorage("readerSpeechPlayerHeight") var speechPlayerHeight = -1.0
    @AppStorage("readerSpeechPlayerTrailing") var speechPlayerTrailing = false
    @State var currentPage = 1
    @State var totalPages = 1
    struct ReturnPoint {
        let chapter: Int
        let position: Int
    }
    @State var returnPoint: ReturnPoint?
    @State var returnPointGeneration = 0
    struct ChapterScrub {
        let generation: Int
        var fraction: Double
        let resumeSpeechPaused: Bool?
    }
    @State var chapterScrub: ChapterScrub?
    @State var readerRenderRevision = 0
    struct ChapterNavigation {
        let direction: Int
        let position: Int?
        let generation: Int
    }
    @State var pendingChapter: ChapterNavigation?
    @State var readerBackgroundFrame = CGRect.zero
    @State var spreadStarts: [Int: Int] = [:]
    @State var previousSpreads: [Int: Int] = [:]
    @State var httpTTSEngines: [HttpTTS] = []
    @State var resumesSpeechAfterChapterLoad = false
    @State var speechTimerTask: Task<Void, Never>?
    @State var progressSaveTask: Task<Void, Never>?
    @State var progressSaveGeneration = 0
    @State var speechStartGeneration = 0
    @State var isSavingBookmark = false
    @ScaledMetric(relativeTo: .body) var toolbarIconSize = 21
    @AppStorage("textSize") var fontSize = 20.0
    @AppStorage("letterSpacing") var letterSpacing = 0.1
    @AppStorage("lineSpacingExtra") var lineSpacing = 12.0
    @AppStorage("paragraphSpacing") var paragraphSpacing = 2.0
    @AppStorage("paragraphIndent") var paragraphIndent = "　　"
    @AppStorage("paddingLeft") var paddingLeft = 16.0
    @AppStorage("paddingRight") var paddingRight = 16.0
    @AppStorage("paddingTop") var paddingTop = 6.0
    @AppStorage("paddingBottom") var paddingBottom = 6.0
    @AppStorage("textBold") var fontWeight = 0
    @AppStorage("textFont") var fontPath = ""
    @AppStorage("titleMode") var titleMode = 0
    @AppStorage("titleSize") var titleSize = 0.0
    @AppStorage("titleTopSpacing") var titleTopSpacing = 0.0
    @AppStorage("titleBottomSpacing") var titleBottomSpacing = 24.0
    @AppStorage("underlineMode") var underlineMode = 0
    @AppStorage("headerPaddingBottom") var headerPaddingBottom = 0.0
    @AppStorage("headerPaddingLeft") var headerPaddingLeft = 16.0
    @AppStorage("headerPaddingRight") var headerPaddingRight = 16.0
    @AppStorage("headerPaddingTop") var headerPaddingTop = 0.0
    @AppStorage("footerPaddingBottom") var footerPaddingBottom = 6.0
    @AppStorage("footerPaddingLeft") var footerPaddingLeft = 16.0
    @AppStorage("footerPaddingRight") var footerPaddingRight = 16.0
    @AppStorage("footerPaddingTop") var footerPaddingTop = 6.0
    @AppStorage("showHeaderLine") var showHeaderLine = false
    @AppStorage("showFooterLine") var showFooterLine = true
    @AppStorage("tipHeaderLeft") var tipHeaderLeft = 2
    @AppStorage("tipHeaderMiddle") var tipHeaderMiddle = 0
    @AppStorage("tipHeaderRight") var tipHeaderRight = 3
    @AppStorage("tipFooterLeft") var tipFooterLeft = 1
    @AppStorage("tipFooterMiddle") var tipFooterMiddle = 0
    @AppStorage("tipFooterRight") var tipFooterRight = 6
    @AppStorage("headerMode") var headerMode = 0
    @AppStorage("footerMode") var footerMode = 0
    @AppStorage("readerTheme") var theme = "wechat"
    @AppStorage("autoReadSpeed") var autoReadSpeed = 10
    @AppStorage("ttsFollowSys") var ttsFollowSystem = true
    @AppStorage("ttsSpeechRate") var ttsSpeechRate = 5
    @AppStorage("appTtsEngine") var appTTSEngine = ""
    @AppStorage("systemTtsVoice") var systemTTSVoice = ""
    @AppStorage("readAloudByPage") var readAloudByPage = false
    @AppStorage("streamReadAloudAudio") var streamReadAloudAudio = true
    @AppStorage("readAloudWakeLock") var readAloudWakeLock = false
    @AppStorage("ignoreAudioFocus") var ignoreAudioFocus = false
    @AppStorage("pauseReadAloudWhilePhoneCalls") var pauseReadAloudWhilePhoneCalls = false
    @AppStorage("mediaButtonPerNext") var mediaButtonPerNext = false
    /// 睡眠定时只对本次朗读生效，不持久化：默认不定时，在朗读控制条上按需开启。
    @State var speechTimer: ReaderSpeechTimer?
    @State var showsSpeechTimer = false
    @State var showsCustomSpeechTimer = false
    @State var showsSpeechRate = false
    @State var customSpeechTimerMinutes = 45
    @AppStorage("lastCustomSpeechTimerMinutes") var lastCustomSpeechTimerMinutes = 45
    @AppStorage("speechTimerFinishChapter") var speechTimerFinishChapter = false
    @AppStorage("readerFullJustify") var fullJustify = true
    @AppStorage("readerKeepScreenOn") var keepScreenOn = false
    @AppStorage("readerTapX1") var tapX1 = 1.0 / 3
    @AppStorage("readerTapX2") var tapX2 = 2.0 / 3
    @AppStorage("readerTapY1") var tapY1 = 1.0 / 3
    @AppStorage("readerTapY2") var tapY2 = 2.0 / 3
    @AppStorage("readerScrollsToTop") var scrollsToTop = false
    @AppStorage("readerHideHomeIndicator") var hideHomeIndicator = false
    @AppStorage("readerHideStatusBar") var hideStatusBar = false
    @AppStorage("readerBrightness") var storedReaderBrightness = 0.0
    @AppStorage("readerUseBackgroundImage") var useBackgroundImage = false
    @AppStorage("themeMode") var themeMode = "0"
    @AppStorage("enableReadRecord") var enableReadRecord = true
    @State var pageAnimation: Int
    @AppStorage("screenOrientation") var screenOrientation = "0"
    @AppStorage("clickActionTopLeft") var clickActionTL = 2
    @AppStorage("clickActionTopCenter") var clickActionTC = 2
    @AppStorage("clickActionTopRight") var clickActionTR = 1
    @AppStorage("clickActionMiddleLeft") var clickActionML = 2
    @AppStorage("clickActionMiddleRight") var clickActionMR = 1
    @AppStorage("clickActionBottomLeft") var clickActionBL = 2
    @AppStorage("clickActionBottomCenter") var clickActionBC = 1
    @AppStorage("clickActionBottomRight") var clickActionBR = 1

    init(book: Book, chapters: [BookChapter], initialIndex: Int, source: BookSource) {
        _pageAnimation = State(initialValue: book.readConfig?.pageAnim.flatMap { $0 >= 0 ? $0 : nil }
            ?? Self.globalPageAnimation())
        _model = StateObject(wrappedValue: ReaderViewModel(
            book: book,
            chapters: chapters,
            initialIndex: initialIndex,
            source: source
        ))
    }

    init(book: Book, chapters: [BookChapter], initialIndex: Int, usesEPUBLayout: Bool = true) {
        self.usesEPUBLayout = usesEPUBLayout
        _pageAnimation = State(initialValue: book.readConfig?.pageAnim.flatMap { $0 >= 0 ? $0 : nil }
            ?? Self.globalPageAnimation())
        _model = StateObject(wrappedValue: ReaderViewModel(
            book: book,
            chapters: chapters,
            initialIndex: initialIndex
        ))
    }

    init(demoBook book: Book, chapters: [BookChapter], initialIndex: Int, content: String) {
        var readerChapters = chapters
        var readerInitialIndex = initialIndex
        var readerContent = content
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiScrollRegression") {
            readerChapters = (0..<80).map {
                BookChapter(url: "demo://scroll/\($0)", title: "第\($0 + 1)章 · 连续阅读", bookUrl: book.bookUrl, index: $0)
            }
            readerInitialIndex = 20
            if arguments.contains("-uiShortChapters") { readerContent = "短章正文，继续向下可以自然读到下一章。" }
        }
        #endif
        _pageAnimation = State(initialValue: book.readConfig?.pageAnim.flatMap { $0 >= 0 ? $0 : nil }
            ?? Self.globalPageAnimation())
        #if DEBUG
        if arguments.contains("-uiReaderFailure") {
            _model = StateObject(wrappedValue: ReaderViewModel(
                book: book, chapters: readerChapters, initialIndex: readerInitialIndex,
                source: BookSource(bookSourceUrl: "https://reader-failure.invalid", bookSourceName: "正文失败测试源"),
                service: ReaderFailureTestLoader()
            ))
            return
        }
        #endif
        _model = StateObject(wrappedValue: ReaderViewModel(
            demoBook: book,
            chapters: readerChapters,
            initialIndex: readerInitialIndex,
            content: readerContent
        ))
    }

    init(stylePreview: Bool) {
        let book = Book(bookUrl: "demo://reading-style-preview", name: "阅读排版预览", author: "示例正文")
        let chapter = BookChapter(url: "demo://reading-style-preview/chapter", title: "第一章 · 窗边的光", bookUrl: book.bookUrl, index: 0)
        let paragraphs = [
            "清晨，阳光穿过窗帘，在书页上留下温暖的光影。远处传来几声鸟鸣，街道正缓缓醒来。她翻开昨天读到的那一页，继续寻找故事里的答案。",
            "这是一段用于调整阅读样式的示例正文。试着拖动上、下、左、右边距，观察文字区域如何变化；彩色区域表示对应的留白。松开滑块，设置面板就会恢复。",
            "一阵风吹过，窗外的树叶轻轻摇晃。文字在纸上安静排列，每一行都有自己的位置，每一页也留着恰到好处的空白。"
        ]
        self.init(demoBook: book, chapters: [chapter], initialIndex: 0, content: Array(repeating: paragraphs.joined(separator: "\n\n"), count: 6).joined(separator: "\n\n"))
        isStylePreview = stylePreview
        _showsStyleControls = State(initialValue: stylePreview)
    }

    var body: some View {
        if usesEPUBLayout, book.origin == "local", URL(string: book.bookUrl)?.pathExtension.lowercased() == "epub" {
            EPUBReaderView(book: book, chapters: model.chapters, initialIndex: model.currentIndex)
        } else {
            textReaderBody
        }
    }

    var textReaderBody: some View {
        readerCanvas
        .readingTabBarHidden()
        .navigationBarBackButtonHidden(true)
        .background {
            ReaderInteractivePopEnabler()
                .frame(width: 0, height: 0)
        }
        .statusBarHidden(hideStatusBar)
        .readingHomeIndicatorHidden(hideHomeIndicator)
        .overlay(alignment: .top) {
            if showsReaderMenu && !(followsSpeechPosition && (speech.isSpeaking || speech.isPaused)) {
                readerTopChrome
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.22), value: showsReaderMenu)
        .onAppear {
            if isStylePreview {
                backgroundImage = ReaderBackgroundStore.load()
                return
            }
            activity.beginReading(book)
            model.resumePreloading()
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
            backgroundImage = ReaderBackgroundStore.load()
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
            speech.onNextChapter = nil
            speech.onPreviousChapter = nil
            speech.onRemoteStop = nil
        }
        .overlay(alignment: .bottom) {
            if showsReaderMenu {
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
        .overlay { speechMiniPlayerOverlay }
        .overlay(alignment: .bottomLeading) { readerPlaybackNotice }
        .overlay(alignment: .bottomTrailing) {
            if !showsSpeechPositionOverlay, returnPoint != nil, !showsReaderMenu, !showsTableOfContents, !showsStyleControls {
                Button(action: returnToPreviousPosition) {
                    Label("回到刚才", systemImage: "arrow.uturn.backward")
                        .font(.footnote)
                        .padding(.horizontal, 12).frame(minHeight: 36)
                        .background(Capsule().fill(backgroundColor.opacity(0.92)))
                        .overlay(Capsule().stroke(foregroundColor.opacity(0.2), lineWidth: 0.5))
                        .foregroundStyle(foregroundColor)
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
        .overlay(alignment: .bottom) {
            // 浮在正文上，不压缩正文区域，避免显示/隐藏时重新分页。
            if showsAutoReadControls && !showsReaderMenu && !showsStyleControls {
                ZStack(alignment: .bottom) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { showsAutoReadControls = false }
                        .accessibilityHidden(true)
                    autoReadControls.padding(.horizontal, 12).padding(.bottom, readerFloatingBottomInset)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsAutoReadControls)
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
            if showsStyleControls {
                ReadingPreviewPanel(activeSlider: $activeSlider, expanded: true, bottomAnchored: true,
                                    sliderBottomClearance: footerSliderClearance, dismiss: {
                    if isStylePreview { dismiss() } else { showsStyleControls = false }
                }) { styleControls }
            }
        }
        .onChange(of: showsStyleControls) { shown in
            if shown { showsReaderMenu = false }
            else { activeSlider = nil }
        }
        .onChange(of: showsAutoReadControls) { shown in
            if shown { showsReaderMenu = false }
            else { activeSlider = nil }
        }
        .readingSelectionSheet(isPresented: $showsContentSearch) {
            contentSearchSheet
        }
        .readingSelectionSheet(item: $sourceSwitchBook) { currentBook in
            ReadingNavigationStack {
                SourceSwitchView(book: currentBook, sources: sourceLibrary.sources) { report, source in
                    Task {
                        await progressSaveTask?.value
                        await activity.endReading(book)
                        await library.replace(oldBookURL: book.bookUrl, with: report.book)
                        pendingChapter = nil
                        spreadStarts = [:]
                        previousSpreads = [:]
                        model.applySourceSwitch(report, source: source)
                        readerPosition = report.book.durChapterPos
                        readerJumpPosition = nil
                        readerPageRanges = []
                        readerRenderRevision &+= 1
                        activity.beginReading(report.book)
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showsReplaceRules) {
            ReadingNavigationStack { ReplaceRuleManagementView() }
        }
        .readingSelectionSheet(isPresented: $showsSpeechSettings) {
            ReadingNavigationStack {
                speechSettings.toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { showsSpeechSettings = false } }
                }
            }
        }
        .fullScreenCover(isPresented: $showsContentEditor) { contentEditor }
        .fullScreenCover(item: $selectionRule, content: selectionRuleEditor)
        .task(id: model.chapterLoadGeneration) {
            guard !isStylePreview else { return }
            let needsInitialPosition = !model.hasLoadedCurrentChapter
            if let pending = progressSaveTask {
                let pendingGeneration = progressSaveGeneration
                await pending.value
                // A newer page callback may have scheduled another save while
                // this chapter task was waiting. Never erase that newer task's
                // handle, or a subsequent chapter transition could skip it.
                if progressSaveGeneration == pendingGeneration {
                    progressSaveTask = nil
                }
            }
            readerJumpPosition = nil
            speechFollowPosition = nil
            readerPageRanges = []
            if needsInitialPosition { readerPosition = model.requestedPosition }
            await model.load(rules: model.usesReplaceRules ? replaceRules.rules : [])
            guard !Task.isCancelled else { return }
            if needsInitialPosition {
                readerPosition = pageAnimation == 3
                    ? continuousPosition(model.requestedPosition, content: model.content)
                    : min(model.requestedPosition, max(model.content.utf16.count - 1, 0))
            }
            if let chapter = model.currentChapter, !model.content.isEmpty {
                visitedChapters.insert(chapter.title)
                await library.updateProgress(for: book, chapter: chapter, position: readerPosition)
            }
            if resumesSpeechAfterChapterLoad {
                resumesSpeechAfterChapterLoad = false
                if model.content.isEmpty {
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
        .task(id: "\(model.chapterLoadGeneration):\(pageAnimation == 3):\(model.hasLoadedCurrentChapter):\(model.scrollRevision)") {
            guard model.hasLoadedCurrentChapter else { return }
            if pageAnimation == 3 {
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
            if pageAnimation != 3 {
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
        .onChange(of: mediaButtonPerNext) { speech.updateChapterCommands($0) }
        .onChange(of: systemTTSVoice) { _ in
            if selectedHTTPEngine == nil, model.book.readConfig?.ttsVoice == nil { restartSpeechAfterReaderLayoutChange() }
        }
        .onChange(of: appTTSEngine) { _ in
            if model.book.readConfig?.ttsEngine == nil { restartSpeechAfterReaderLayoutChange() }
        }
        .onChange(of: streamReadAloudAudio) { _ in restartSpeechAfterReaderLayoutChange() }
        .onReceive(NotificationCenter.default.publisher(for: .legadoConfigurationChanged).receive(on: RunLoop.main)) { _ in
            backgroundImage = ReaderBackgroundStore.load()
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
        .overlay { speechTimerOverlay }
        .overlay { speechRateOverlay }
    }

    var readerCanvas: some View {
        ZStack {
            backgroundColor.ignoresSafeArea(.container)
            if let image = activeBackgroundImage {
                GeometryReader { geometry in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .onAppear { readerBackgroundFrame = geometry.frame(in: .global) }
                        .onChange(of: geometry.frame(in: .global)) { readerBackgroundFrame = $0 }
                }
                .ignoresSafeArea(.container)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            readerContent
            readerMenuDismissOverlay
        }
    }

    @ViewBuilder var readerContent: some View {
        if pageAnimation != 3,
           (model.isLoading && model.content.isEmpty) || (model.content.isEmpty && !model.hasLoadedCurrentChapter) {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在打开本章")
                    .font(.subheadline.weight(.medium))
                Text(model.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(foregroundColor)
            .contentShape(Rectangle())
            .onTapGesture { showsReaderMenu.toggle() }
            .transition(.opacity)
        } else if pageAnimation != 3, model.content.isEmpty && model.hasLoadedCurrentChapter {
            VStack(spacing: 18) {
                Image(systemName: "text.page.slash").font(.largeTitle)
                Text(model.currentChapterError == nil ? "正文为空" : "本章加载失败").font(.title3.weight(.semibold))
                Text(model.currentChapterError ?? "本章暂无正文。")
                    .font(.subheadline).multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                readerRecoveryActions
                Button("打开阅读菜单") { showsReaderMenu = true }
                    .accessibilityIdentifier("reader.failureMenu")
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(foregroundColor)
        } else {
            GeometryReader { geometry in
                let twoPages = readerUsesFacingPages(in: geometry.size)
                VStack(spacing: 0) {
                    if headerVisible || (headerMode == 0 && activeSlider?.id.hasPrefix("页眉") == true) {
                        readerTipBar(isHeader: true)
                            .overlay { marginGuides(group: "页眉", top: headerPaddingTop, bottom: headerPaddingBottom, left: headerPaddingLeft, right: headerPaddingRight) }
                    }
                    readerSurface(twoPages: twoPages)
                        .overlay { if showsClickActionSettings { clickActionSettings } }
                        .clipped()
                        .padding(.top, CGFloat(max(paddingTop, 0)))
                        .padding(.bottom, CGFloat(max(paddingBottom, 0)))
                        .overlay { marginGuides(group: "正文", top: paddingTop, bottom: paddingBottom, left: paddingLeft, right: paddingRight) }
                    if footerVisible {
                        readerTipBar(isHeader: false)
                            .overlay { marginGuides(group: "页脚", top: footerPaddingTop, bottom: footerPaddingBottom, left: footerPaddingLeft, right: footerPaddingRight) }
                    }
                }
                .frame(maxWidth: twoPages ? .infinity : readingColumnMaxWidth)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    if let error = model.currentChapterError, !showsReaderMenu {
                        VStack(spacing: 10) {
                            Text(model.content.isEmpty ? "本章加载失败" : "本章加载不完整").font(.subheadline.weight(.semibold))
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
        }
    }

    var readerRecoveryActions: some View {
        HStack(spacing: 16) {
            Button {
                Task {
                    if pageAnimation == 3, model.scrollChapters.contains(where: { $0.id == model.currentIndex }) {
                        await model.retryContinuousChapter(index: model.currentIndex, rules: model.usesReplaceRules ? replaceRules.rules : [])
                    } else {
                        await model.load(rules: model.usesReplaceRules ? replaceRules.rules : [], forceRefresh: true)
                    }
                }
            } label: {
                Label(model.scrollRetries.contains(model.currentIndex) ? "重试中…" : "重试本章", systemImage: "arrow.clockwise")
            }
            .disabled(model.isLoading || model.scrollRetries.contains(model.currentIndex))
            .accessibilityIdentifier("reader.retryChapter")
            if model.canEditContent {
                Button(action: openSourceSwitch) {
                    Label("换源", systemImage: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("reader.failureChangeSource")
            }
        }
        .readingSecondaryButtonStyle()
    }

    func openSourceSwitch() {
        stopSpeechIfNeeded()
        isAutoReading = false
        saveProgress(immediate: true)
        showsReaderMenu = false
        sourceSwitchBook = model.bookForSourceSwitch(position: readerPosition)
    }

    @ViewBuilder func readerSurface(twoPages: Bool) -> some View {
        if pageAnimation == 3 {
            ReaderScrollView(
                configuration: readerTextConfiguration(twoPages: twoPages),
                chapters: model.scrollChapters,
                resetID: model.scrollRevision,
                activeIndex: model.currentIndex,
                loadingAhead: model.isLoadingScrollAhead,
                loadingBehind: model.isLoadingScrollBehind,
                onNeedChapters: { direction in
                    Task { await model.extendContinuousReading(direction: direction, rules: model.usesReplaceRules ? replaceRules.rules : []) }
                },
                onPositionChanged: { index, position in
                    if followsSpeechPosition, speech.isSpeaking || speech.isPaused, index != model.currentIndex { return }
                    if index != model.currentIndex {
                        saveProgress(immediate: true)
                        model.updateContinuousPosition(chapter: index)
                        readerJumpPosition = nil
                    }
                    let resolved = min(max(position, 0), model.content.utf16.count)
                    if readerPosition != resolved { readerPosition = resolved }
                },
                onRetainChapters: { model.retainContinuousChapters($0) }
            )
        } else {
            readerTextConfiguration(twoPages: twoPages)
        }
    }

    func readerTextConfiguration(twoPages: Bool = false) -> ReaderTextView {
        ReaderTextView(
            text: readerDisplayText,
            title: model.title,
            previousTitle: model.canGoPrevious ? model.previousTitle : nil,
            previousText: pageAnimation == 3 ? model.previousContent : "",
            isPreviousReady: model.isPreviousWindowReady,
            continuationTitle: model.canGoNext ? model.continuationTitle : nil,
            continuationText: pageAnimation == 3 || twoPages ? model.continuationContent : "",
            isContinuationReady: model.isContinuationWindowReady && (!twoPages || model.continuationChapterError == nil),
            isVolume: model.currentChapter?.isVolume == true,
            fontSize: fontSize,
            fontPath: fontPath,
            letterSpacing: letterSpacing,
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            paragraphIndent: paragraphIndent,
            paddingLeft: paddingLeft,
            paddingRight: paddingRight,
            paddingTop: 0,
            paddingBottom: 0,
            headerInset: 0,
            footerInset: 0,
            fontWeight: fontWeight,
            titleMode: titleMode,
            titleSize: titleSize,
            titleTopSpacing: titleTopSpacing,
            titleBottomSpacing: titleBottomSpacing,
            underlineMode: underlineMode,
            isSelectable: true,
            fullJustify: fullJustify,
            pageAnimation: pageAnimation,
            isEInkMode: themeMode == "3",
            clickActions: clickActions,
            backgroundColor: activeBackgroundImage == nil ? resolvedStyle.background : .clear,
            foregroundColor: resolvedStyle.foreground,
            requestedPosition: pageAnimation == 3 ? readerPosition : model.requestedPosition,
            jumpPosition: readerJumpPosition,
            renderRevision: readerRenderRevision,
            chapterRevision: model.chapterLoadGeneration,
            chapterIndex: model.currentIndex,
            usesTwoPages: twoPages,
            spreadStartPosition: model.requestedPosition == Int.max
                ? (spreadStarts[model.currentIndex] ?? 0) : min(model.requestedPosition, model.content.utf16.count),
            previousSpreadChapter: previousSpreads[model.currentIndex],
            pageBackgroundColor: resolvedStyle.background,
            pageBackgroundImage: activeBackgroundImage,
            pageBackgroundFrame: readerBackgroundFrame,
            readerPosition: $readerPosition,
            pageRanges: $readerPageRanges,
            currentPage: $currentPage,
            totalPages: $totalPages,
            isAutoReading: isAutoReading,
            isAutoReadPaused: pausesAutoReading,
            isLoadingNextChapter: isWaitingForNextChapter,
            secondsPerScreen: Double(autoReadSpeed),
            onReachedEnd: { boundaryPosition in
                if pageAnimation == 3 {
                    requestNextChapter()
                    return
                }
                if model.canGoNext {
                    showsReaderMenu = false
                    readerPosition = boundaryPosition
                    readerJumpPosition = nil
                    // Keep every chapter in its own TextKit document. Appending
                    // text here makes the absolute UTF-16 offset belong to the
                    // previous chapter while progress is saved under the next.
                    advanceToPreparedPagedChapter(1)
                } else {
                    isAutoReading = false
                }
            },
            onReachedStart: { boundaryPosition, spreadChapter in
                if pageAnimation == 3 {
                    requestPreviousChapter()
                    return
                }
                guard model.canGoPrevious else { return }
                showsReaderMenu = false
                readerPosition = boundaryPosition
                readerJumpPosition = nil
                if let spreadChapter {
                    pendingChapter = nil
                    saveProgress(immediate: true)
                    model.select(index: spreadChapter, position: Int.max)
                    return
                }
                advanceToPreparedPagedChapter(-1)
            },
            onEnteredPrevious: { position in
                guard pageAnimation == 3, model.canGoPrevious, model.hasPreviousWindow else { return }
                saveProgress(immediate: true)
                readerPosition = continuousPosition(position, content: model.previousContent)
                readerJumpPosition = nil
                model.promotePrevious(position: readerPosition)
            },
            onEnteredContinuation: { position in
                guard model.canGoNext, model.hasContinuationWindow else { return false }
                if pageAnimation != 3 {
                    let finished = position >= model.continuationContent.utf16.count
                    if finished, !model.hasChapterAfterContinuation {
                        isAutoReading = false
                        return false
                    }
                    let origin = model.currentIndex
                    advanceToPreparedPagedChapter(1, position: position)
                    if finished {
                        saveProgress(immediate: true)
                        model.goNext()
                        readerPosition = 0
                        spreadStarts[model.currentIndex] = 0
                        previousSpreads[model.currentIndex] = origin
                    }
                    return true
                }
                saveProgress(immediate: true)
                readerPosition = continuousPosition(position, content: model.continuationContent)
                readerJumpPosition = nil
                model.promoteContinuation(position: readerPosition)
                return true
            },
            onDeferredRender: { readerRenderRevision &+= 1 },
            onCancelNextLoading: { pendingChapter = nil },
            onPageChanged: pageDidChange,
            onTapAction: handleTapAction,
            onAddPurification: addPurificationRule,
            onManualNavigation: {
                returnPoint = nil
                if speech.isSpeaking || speech.isPaused {
                    followsSpeechPosition = false
                    readerJumpPosition = nil
                }
            },
            speechFollowPosition: followsSpeechPosition && speechChapterIndex == model.currentIndex
                && (speech.isSpeaking || speech.isPaused) ? speechFollowPosition : nil,
            speechRange: speechParagraphRange,
            speechIsPaused: speech.isPaused,
            onSpeakParagraph: paragraphSpeechAction,
            followingChapterIndex: model.nextReadableIndex,
            tapX1: tapX1, tapX2: tapX2, tapY1: tapY1, tapY2: tapY2, scrollsToTop: scrollsToTop
        )
    }

    @ViewBuilder var readerMenuDismissOverlay: some View {
        if showsReaderMenu {
            Color.black
                .opacity(resolvedStyle.id == "night" ? 0.08 : 0.03)
                .ignoresSafeArea()
                .contentShape(ReaderMenuDismissShape())
                .onTapGesture { showsReaderMenu = false }
                .accessibilityHidden(true)
        }
    }

    func readerUsesFacingPages(in size: CGSize) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && size.width > size.height && pageAnimation != 3
    }

    var readingColumnMaxWidth: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 760 : .greatestFiniteMagnitude
    }

    var adjacentReadiness: Int {
        (model.isPreviousWindowReady ? 1 : 0) | (model.isContinuationWindowReady ? 2 : 0)
    }

    var readerDisplayText: String {
        if !model.content.isEmpty { return model.content }
        if pageAnimation == 3 {
            return String(repeating: "\n", count: 80)
        }
        if model.isLoading || !model.hasLoadedCurrentChapter {
            return "正文正在后台加载…\n\n你可以继续向下滚动，下一章已经提前生成。"
        }
        let reason = model.diagnostics.first?.message ?? "当前书源没有返回正文。"
        return "本章加载失败\n\n\(reason)\n\n本章位置会保留，请继续向下进入下一章。"
    }

    func continuousPosition(_ position: Int, content: String) -> Int {
        let length = content.isEmpty ? 80 : content.utf16.count
        return min(max(position, 0), max(length - 1, 0))
    }

    var activeBackgroundImage: UIImage? {
        themeMode != "3" && useBackgroundImage ? backgroundImage : nil
    }

    var backgroundColor: Color {
        Color(uiColor: resolvedStyle.background)
    }

    var foregroundColor: Color {
        Color(uiColor: resolvedStyle.foreground)
    }

    var isAppDark: Bool {
        ReaderStylePreset.isAppDark(themeMode: themeMode, colorScheme: appColorScheme)
    }

    var resolvedStyle: ReaderStylePreset {
        ReaderStylePreset.resolve(theme, themeMode: themeMode, colorScheme: appColorScheme)
    }

    var headerVisible: Bool {
        switch headerMode {
        case 1: true
        case 2: false
        default: hideStatusBar
        }
    }

    var footerVisible: Bool { footerMode == 0 }

    var readerFloatingBottomInset: CGFloat {
        footerVisible ? footerRowHeight + footerPaddingBottom + 12 : 16
    }

    var footerSliderClearance: CGFloat {
        guard footerVisible, activeSlider?.id.hasPrefix("页脚") == true else { return 0 }
        return footerPaddingBottom + ceil(UIFont.systemFont(ofSize: 12).lineHeight)
    }

    var isWaitingForNextChapter: Bool {
        pendingChapter?.direction == 1 && pendingChapter?.generation == model.chapterLoadGeneration
    }
    var isWaitingForPreviousChapter: Bool {
        pendingChapter?.direction == -1 && pendingChapter?.generation == model.chapterLoadGeneration
    }

    var pausesAutoReading: Bool {
        isWaitingForNextChapter
            || isWaitingForPreviousChapter
            || showsReaderMenu
            || showsTableOfContents
            || showsBookmarks
            || illustrationChapter != nil
            || showsStyleControls
            || showsContentSearch
            || showsReplaceRules
            || showsSpeechSettings
            || showsClickActionSettings
            || showsContentEditor
    }

    func readerTipBar(isHeader: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            readerTipRow(
                isHeader ? [tipHeaderLeft, tipHeaderMiddle, tipHeaderRight] : [tipFooterLeft, tipFooterMiddle, tipFooterRight],
                date: context.date,
                showDivider: isHeader ? showHeaderLine : showFooterLine,
                isHeader: isHeader
            )
            .allowsHitTesting(false)
            .background {
                if !isHeader {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ReaderFooterHeightKey.self, value: geometry.size.height)
                    }
                }
            }
            .padding(.top, isHeader ? headerPaddingTop : footerPaddingTop)
            .padding(.bottom, isHeader ? headerPaddingBottom : footerPaddingBottom)
        }
    }

    func readerTipRow(
        _ values: [Int], date: Date, showDivider: Bool, isHeader: Bool, previewScale: CGFloat? = nil
    ) -> some View {
        let scale = previewScale ?? 1
        let middle = readerTipText(values[1], date: date)
        let hasCenter = !middle.isEmpty
        return HStack(spacing: 8) {
            Text(readerTipText(values[0], date: date))
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasCenter {
                Text(middle)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            Text(readerTipText(values[2], date: date))
                .fixedSize(horizontal: !hasCenter, vertical: false)
                .frame(maxWidth: hasCenter ? .infinity : nil, alignment: .trailing)
                .accessibilityIdentifier(isHeader ? "reader.headerRight" : "reader.footerRight")
        }
        .font(.system(size: 12))
        .foregroundStyle(foregroundColor)
        .lineLimit(1)
        .padding(.leading, (isHeader ? headerPaddingLeft : footerPaddingLeft) * scale)
        .padding(.trailing, (isHeader ? headerPaddingRight : footerPaddingRight) * scale)
        .overlay(alignment: .bottom) {
            if showDivider { Divider().overlay(foregroundColor.opacity(0.35)) }
        }
    }

    func readerTipText(_ value: Int, date: Date) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let batteryValue = UIDevice.current.batteryLevel
        let battery = batteryValue >= 0 ? Int((batteryValue * 100).rounded()) : 100
        let chapterCount = max(model.chapters.filter { !$0.isVolume }.count, 1)
        let readableIndex = model.chapters.prefix(model.currentIndex + 1).filter { !$0.isVolume }.count
        let chapterFraction = chapterPageFraction
        let progress = min(max((Double(max(readableIndex - 1, 0)) + chapterFraction) / Double(chapterCount), 0), 1)
        let progressText = String(format: "%.1f%%", progress * 100)
        switch value {
        case 1: return model.title
        case 2: return time
        case 3: return "▰"
        case 4: return "\(currentPage)/\(totalPages)"
        case 5: return progressText
        case 6: return "\(currentPage)/\(totalPages)  \(progressText)"
        case 7: return book.name
        case 8: return "\(time) ▰"
        case 9: return "\(time) \(battery)%"
        case 10: return "\(battery)%"
        case 11: return "\(readableIndex)/\(chapterCount)"
        default: return ""
        }
    }

    var readerChromeTint: Color {
        .primary
    }

    @ViewBuilder var readerChromeBackground: some View {
        if resolvedStyle.id == "night" {
            Color(uiColor: .secondarySystemBackground)
        } else {
            Color(uiColor: .systemBackground)
        }
    }

    var bookProgress: Double {
        let chapter = max(model.chapters.filter { !$0.isVolume }.count, 1)
        let readable = model.chapters.prefix(model.currentIndex + 1).filter { !$0.isVolume }.count
        let pagePart = chapterReadingProgress
        return min(max((Double(max(readable - 1, 0)) + pagePart) / Double(chapter), 0), 1)
    }

    var chapterPageFraction: Double {
        guard totalPages > 1 else { return 1 }
        return min(max(Double(max(currentPage - 1, 0)) / Double(totalPages - 1), 0), 1)
    }

    var chapterReadingProgress: Double {
        chapterPageFraction
    }

    var chapterProgressBinding: Binding<Double> {
        Binding(get: { chapterScrub?.fraction ?? chapterReadingProgress }, set: { fraction in
            chapterScrub?.fraction = fraction
            seekChapter(to: fraction)
        })
    }

    func editChapterProgress(_ editing: Bool) {
        if editing {
            rememberReturnPoint()
            let paused: Bool? = speech.isSpeaking || speech.isPaused ? speech.isPaused : nil
            let scrub = ChapterScrub(generation: model.chapterLoadGeneration, fraction: chapterReadingProgress, resumeSpeechPaused: paused)
            isAutoReading = false
            stopSpeechIfNeeded(endingSession: false)
            pendingChapter = nil
            progressSaveTask?.cancel()
            chapterScrub = scrub
        } else if let scrub = chapterScrub {
            chapterScrub = nil
            guard scrub.generation == model.chapterLoadGeneration else { return }
            seekChapter(to: scrub.fraction, resumeSpeechPaused: scrub.resumeSpeechPaused)
        }
    }

    func seekChapter(to fraction: Double, resumeSpeechPaused: Bool? = nil) {
        guard !model.content.isEmpty else { return }
        let position = ReaderPositionResolver.chapterPosition(fraction: fraction, text: model.content,
            pageRanges: readerPageRanges)
        readerPosition = position
        if let scrub = chapterScrub {
            guard scrub.generation == model.chapterLoadGeneration else { return }
            readerJumpPosition = position
            return
        }
        let paused = resumeSpeechPaused ?? (speech.isSpeaking || speech.isPaused ? speech.isPaused : nil)
        pendingChapter = nil
        isAutoReading = false
        stopSpeechIfNeeded(endingSession: false)
        readerJumpPosition = nil
        let generation = model.chapterLoadGeneration
        let speechGeneration = speechStartGeneration
        DispatchQueue.main.async {
            guard model.chapterLoadGeneration == generation, speechStartGeneration == speechGeneration, chapterScrub == nil else { return }
            readerJumpPosition = position
            if let paused { configureSpeech(); startConfiguredSpeech(startsPaused: paused) }
        }
        saveProgress(immediate: true)
    }

}

#if DEBUG
private struct ReaderFailureTestLoader: ChapterContentLoading {
    func loadContent(book: Book, chapter: BookChapter, source: BookSource, nextChapterURL: String?, maxPages: Int) async -> ChapterContentReport {
        .init(content: ProcessInfo.processInfo.arguments.contains("-uiReaderPartialFailure") ? "本章只加载了第一页正文。" : "",
              diagnostics: [.init(severity: .error, code: "content.request", message: "测试书源正文请求失败", rule: chapter.url)])
    }
}
#endif

private struct ReaderFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
