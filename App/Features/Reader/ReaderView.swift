@preconcurrency import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReaderView: View {
    var usesEPUBLayout = true, isStylePreview = false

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
    @AppStorage("autoSwitchSourceOnFailure") var autoSwitchSourceOnFailure = true
    @State var sourceLookup: (id: UUID, generation: Int, index: Int, task: Task<AvailableBookSource?, Never>)?
    @State var sourceLookupProgress: (Int, Int)?
    @State var scrolledChapter: Int?
    @State var otherSourcesFailed = false
    @State var sourceSwitchNotice: (id: UUID, name: String, original: BookSourceSwitchReport, source: BookSource, error: String)?
    @State var applyingSourceSwitch = false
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
    @AppStorage("chineseConversion") var chineseConversion = 0
    @State var locateLatest = false
    @State var titlePreviewExpanded = false
    @State var titlePreviewOrigin: ReturnPoint?
    @State var tocLocateRevision = 0
    @State var collapsedVolumeIDs = Set<String>()
    @State var showsDrawerBookmarks = false
    @State var tocDrag: CGFloat = 0
    @State var showsBookmarks = false
    @State var illustrationChapter: BookChapter?
    @State var showsAutoReadControls = false
    @State var showsStyleControls = false
    @State var activeSlider: ReadingSliderPreview?
    @State var styleSection = 0
    @State var showsMoreStyleControls = false
    @State var disclosures = StyleDisclosures()
    @State var inputActions = ReaderInputActions()
    var night = ReaderNightPreferences()
    @State var quickFontAnchor: Int?
    @State var quickFontRepeater: Task<Void, Never>?
    @State var autoReadingActive = false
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
    @State var backgroundImage: ReaderPhotoBackground?
    @State var showsBackgroundPicker = false
    @State var confirmsBackgroundDeletion = false
    @State var showsFontImporter = false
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
    @AppStorage("readerTheme") var theme = ReaderStylePreset.defaultTheme.id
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
    @AppStorage("readerPaper") var readerPaper = ReaderPaper.none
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
        Group { if usesEPUBLayout, book.origin == "local", URL(string: book.bookUrl)?.pathExtension.lowercased() == "epub" {
            EPUBReaderView(book: book, chapters: model.chapters, initialIndex: model.currentIndex)
        } else {
            textReaderBody
        } }.modifier(PrivateReaderGate(book: book))
    }

    var isWaitingForNextChapter: Bool {
        pendingChapter?.direction == 1 && pendingChapter?.generation == model.chapterLoadGeneration
    }
    var isWaitingForPreviousChapter: Bool {
        pendingChapter?.direction == -1 && pendingChapter?.generation == model.chapterLoadGeneration
    }

    var pausesAutoReading: Bool {
        sourceLookupProgress != nil
            || isWaitingForNextChapter
            || isWaitingForPreviousChapter
            || showsReaderMenu
            || showsTableOfContents
            || showsBookmarks
            || illustrationChapter != nil
            || showsStyleControls || (showsAutoReadControls && themeMode != "3")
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
        .font(.system(size: previewScale == nil ? 12 : 11))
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

    var chapterReadingProgress: Double { chapterPageFraction }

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
        if fraction <= 0 { spreadStarts[model.currentIndex] = 0; previousSpreads[model.currentIndex] = nil }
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
