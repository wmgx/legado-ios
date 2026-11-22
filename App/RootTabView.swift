import SwiftUI
import UniformTypeIdentifiers

struct RootTabView: View {
    @EnvironmentObject private var sourceLibrary: SourceLibraryModel
    private enum Tab: Hashable { case bookshelf, explore, my }
    @State private var shelfReset = UUID()
    @State private var resetStartupReader = false
    @State private var myReset = UUID()
    @State private var selection: Tab
    @State private var startupPath: [Book]
    @State private var showsDemoReader = false
    @State private var didOpenDemoReader = false
    @State private var sourceImportIsPresented = false
    @AppStorage("themeMode") private var themeMode = "0"
    private let startupBook: Book?

    init(startupBook: Book? = nil) {
        self.startupBook = startupBook
        _startupPath = State(initialValue: startupBook.map { [$0] } ?? [])
        let arguments = ProcessInfo.processInfo.arguments
        let requested = arguments.firstIndex(of: "-uiDemoTab")
            .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let initial: Tab = switch requested {
        case "explore": .explore
        case "statistics": .my
        case "settings": .my
        default:
            switch UserDefaults.standard.string(forKey: "defaultHomePage") {
            case "explore": .explore
            case "statistics": .my
            case "settings": .my
            default: .bookshelf
            }
        }
        let restoresReading = requested == nil && UserDefaults.standard.bool(forKey: "restoreLastReadingOnLaunch")
        _selection = State(initialValue: restoresReading ? .bookshelf : initial)
    }

    var body: some View {
        TabView(selection: $selection) {
            bookshelfStack.id(shelfReset)
                .tabItem { Label("书架", systemImage: "book.fill") }
                .tag(Tab.bookshelf)

            ExploreView()
                .tabItem { Label("找书", systemImage: "magnifyingglass") }
                .tag(Tab.explore)

            ReadingNavigationStack {
                if requestedDemoPage == "statistics" {
                    ReadingStatisticsView()
                } else if ProcessInfo.processInfo.arguments.contains("-uiDemoRules") {
                    ReplaceRuleManagementView()
                } else if ProcessInfo.processInfo.arguments.contains("-uiDemoHistory") {
                    ReadingHistoryView()
                } else if ProcessInfo.processInfo.arguments.contains("-uiDemoFiles") {
                    FileManagementView()
                } else if ProcessInfo.processInfo.arguments.contains("-uiDemoOtherSettings") {
                    StartupSettingsView()
                } else if ProcessInfo.processInfo.arguments.contains("-uiDemoAbout") {
                    AboutView()
                } else if ProcessInfo.processInfo.arguments.contains("-uiDemoLogs") {
                    DiagnosticLogView()
                } else {
                    SettingsView()
                }
            }
                .id(myReset)
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(Tab.my)
        }
        .onReceive(NotificationCenter.default.publisher(for: PrivateBookAccess.exitReader)) { _ in
            startupPath = []
            resetStartupReader = true
            shelfReset = UUID()
            myReset = UUID()
            selection = .bookshelf
        }
        .onReceive(NotificationCenter.default.publisher(for: PrivateBookAccess.exitShelf)) { _ in
            myReset = UUID()
            selection = .my
        }
        .readingTabBarBackground()
        .preferredColorScheme(themeMode == "2" ? .dark : (themeMode == "1" || themeMode == "3" ? .light : nil))
        .transaction { transaction in
            if themeMode == "3" { transaction.animation = nil }
        }
        .fullScreenCover(item: $sourceLibrary.pendingImport, onDismiss: {
            sourceImportIsPresented = false
            presentSourceNotice()
        }) { pending in
            SourceImportReviewView(pending: pending)
                .environmentObject(sourceLibrary)
                .onAppear { sourceImportIsPresented = true }
        }
        .onChange(of: sourceLibrary.notice?.id) { _ in
            if !sourceImportIsPresented { presentSourceNotice() }
        }
        .tint(ReadingTheme.accent)
        .toggleStyle(SwitchToggleStyle(tint: ReadingTheme.toggleTint))
    }

    @ViewBuilder
    private var bookshelfStack: some View {
        if #available(iOS 16, *), !ReadingCompatibility.usesLegacyUI, startupBook != nil, !resetStartupReader {
            NavigationStack(path: $startupPath) {
                bookshelfContent(legacyStartupBook: nil)
                    .navigationDestination(for: Book.self) { book in
                        BookshelfReadView(book: book, source: sourceLibrary.sources.first { $0.id == book.origin })
                    }
            }
        } else {
            ReadingNavigationStack { bookshelfContent(legacyStartupBook: resetStartupReader ? nil : startupBook) }
        }
    }

    private func bookshelfContent(legacyStartupBook: Book?) -> some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("-uiDemoSourceSwitch") {
                SourceSwitchView(
                    book: DemoContent.books[0],
                    sources: DemoContent.sources,
                    demoCandidates: DemoContent.sourceSwitchCandidates
                ) { _, _ in true }
            } else if ProcessInfo.processInfo.arguments.contains("-uiDemoBookDetail") {
                BookDetailView(
                    demoBook: DemoContent.books[0],
                    source: DemoContent.sources[0],
                    chapters: DemoContent.readerChapters
                )
            } else if requestedDemoPage == "search" {
                SearchView(initialKeyword: automationSearchKeyword)
            } else if requestedDemoPage == "sources" {
                SourceManagementView()
            } else if requestedDemoPage == "rss" {
                RSSHomeView()
            } else if requestedDemoPage == "rss-photo" {
                RSSPhotoView(value: "data:image/png;base64,", source: RssSource(sourceUrl: "https://appearance.invalid", sourceName: "图片外观检查"))
            } else {
                BookshelfView(startupBook: legacyStartupBook)
            }
        }
        .readingNavigationDestination(isPresented: $showsDemoReader) {
            ReaderView(
                demoBook: DemoContent.books[0],
                chapters: DemoContent.readerChapters,
                initialIndex: 0,
                content: DemoContent.readerText
            )
        }
        .task {
            guard !didOpenDemoReader else { return }
            didOpenDemoReader = true
            showsDemoReader = ProcessInfo.processInfo.arguments.contains("-uiDemoReader")
        }
    }

    private func presentSourceNotice() {
        guard let notice = sourceLibrary.notice else { return }
        sourceLibrary.notice = nil
        switch notice.kind {
        case .success:
            Toast.show(notice.detail.isEmpty ? notice.title : notice.detail)
        case .warning:
            Toast.show(notice.title, kind: .warning)
        case .error:
            Toast.reportFailure(notice.title, category: "书源", subject: notice.title, reason: notice.detail)
        }
    }

    private var requestedDemoPage: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-uiDemoTab"), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    private var automationSearchKeyword: String {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-uiAutomationSearch"),
              arguments.indices.contains(index + 1) else { return "" }
        return arguments[index + 1]
    }
}

struct BookshelfReadView: View {
    let book: Book
    let source: BookSource?
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sourceLibrary: SourceLibraryModel
    @State private var showsSourceSwitch = false
    @State private var switchedBook: AvailableBookSource?
    @StateObject private var model = BookshelfReadViewModel()

    var body: some View {
        Group {
            if let switchedBook {
                ReaderView(book: switchedBook.report.book, chapters: switchedBook.report.chapters,
                           initialIndex: switchedBook.report.book.durChapterIndex, source: switchedBook.source)
            } else if !model.chapters.isEmpty, let resolvedBook = model.resolvedBook {
                if let source {
                    ReaderView(
                        book: resolvedBook,
                        chapters: model.chapters,
                        initialIndex: resolvedBook.durChapterIndex,
                        source: source
                    )
                } else {
                    ReaderView(book: resolvedBook, chapters: model.chapters, initialIndex: resolvedBook.durChapterIndex)
                }
            } else {
                ReaderOpeningSurface(book: book) {
                    if !model.isLoading, let errorMessage = model.errorMessage {
                        ReadingUnavailableView {
                            Label("无法打开书籍", systemImage: "book.closed")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            HStack {
                                Button("重试") { Task { await model.load(book: book, source: source) } }
                                if book.origin != "local" {
                                    Button("手动换源") { showsSourceSwitch = true }
                                }
                            }
                            .readingSecondaryButtonStyle()
                        }
                    } else {
                        ProgressView("正在打开…")
                    }
                }
            }
        }
        .task { await model.load(book: book, source: source) }
        .readingSelectionSheet(isPresented: $showsSourceSwitch) {
            ReadingNavigationStack {
                SourceSwitchView(book: book, sources: sourceLibrary.sources) { report, source in
                    guard await library.replace(oldBookURL: book.bookUrl, with: report.book, chapters: report.chapters) else { return false }
                    switchedBook = .init(report: report, source: source)
                    return true
                }
            }
        }
    }
}
