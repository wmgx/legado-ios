import SwiftUI
import OSLog

@main
struct LegadoApp: App {
    @MainActor
    private func flushDiagnosticsInBackground() {
        let background = AppBackgroundTask(name: "DiagnosticLog.flush")
        Task { @MainActor in
            defer { background.end() }
            await SourceQuality.shared.flush()
            try? await DiagnosticLog.shared.flush()
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(LegadoAppDelegate.self) private var appDelegate
    // Child views observe these models through their environment. The scene owns only their lifetime.
    @State private var sourceLibrary: SourceLibraryModel
    @State private var bookLibrary: BookLibraryModel
    @State private var replaceRuleLibrary: ReplaceRuleLibraryModel
    @State private var readingActivity: ReadingActivityModel
    @State private var rssLibrary: RSSLibraryModel
    @State private var ruleSubscriptions: RuleSubscriptionModel
    @State private var ttsLibrary = HttpTTSLibraryModel()
    @State private var pendingTTSImport: HttpTTSImportRequest?
    @State private var pendingTXTImport: LocalBookImportFile?
    @State private var recoveredConfiguration = false
    @State private var recoveryError: String?
    @State private var startupBook: Book?
    @State private var cloudAttached = false

    @State private var wasBackgrounded = false
    @State private var startupCheckReady = false

    init() {
        SourceWebViewExecutorRegistry.shared.register(WKSourceWebViewExecutor())
        let demo = ProcessInfo.processInfo.arguments.contains("-uiDemo")
        _sourceLibrary = State(initialValue: demo
            ? SourceLibraryModel.demo(sources: DemoContent.sources)
            : SourceLibraryModel.live())
        _bookLibrary = State(initialValue: demo
            ? BookLibraryModel.demo(books: DemoContent.books)
            : BookLibraryModel.live())
        _replaceRuleLibrary = State(initialValue: demo
            ? ReplaceRuleLibraryModel.demo()
            : ReplaceRuleLibraryModel.live())
        _readingActivity = State(initialValue: demo
            ? ReadingActivityModel.demo(bookmarks: DemoContent.bookmarks, records: DemoContent.readRecords)
            : ReadingActivityModel.live())
        _rssLibrary = State(initialValue: RSSLibraryModel.live())
        _ruleSubscriptions = State(initialValue: RuleSubscriptionModel())
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if recoveredConfiguration {
                    RootTabView(startupBook: startupBook)
                } else {
                    ZStack {
                        Color(uiColor: .systemBackground).ignoresSafeArea()
                        if let recoveryError {
                            Text(recoveryError).padding()
                        } else {
                            ProgressView()
                        }
                    }
                }
            }
                .environmentObject(sourceLibrary)
                .environmentObject(bookLibrary)
                .environmentObject(replaceRuleLibrary)
                .environmentObject(readingActivity)
                .environmentObject(rssLibrary)
                .environmentObject(ruleSubscriptions)
                .task {
                    let defaults = UserDefaults.standard
                    let shouldResume = defaults.bool(forKey: "restoreLastReadingOnLaunch")
                        && !ProcessInfo.processInfo.arguments.contains("-uiDemo")
                        && !ProcessInfo.processInfo.arguments.contains("-uiDemoTab")
                    do {
                        try await ConfigurationRestoreBatch.recover()
                        if !shouldResume { recoveredConfiguration = true }
                    } catch {
                        Logger(subsystem: "com.epiboly.legado", category: "restore")
                            .error("Failed to replay pending configuration restore")
                        recoveryError = "无法完成上次数据恢复，请重新打开应用重试。"
                        return
                    }
                    async let loadedShelf: Void = bookLibrary.load()
                    await sourceLibrary.load()
                    if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-uiAutomationImportURL"),
                       ProcessInfo.processInfo.arguments.indices.contains(index + 1),
                       let url = URL(string: ProcessInfo.processInfo.arguments[index + 1]) {
                        await sourceLibrary.handleDeepLink(url)
                        if ProcessInfo.processInfo.arguments.contains("-uiAutomation") {
                            sourceLibrary.notice = nil
                        }
                    }
                    await loadedShelf
                    AppDiagnostics.shared.start()
                    Task.detached(priority: .utility) { BookSourceRuntimeStore.shared.removeTemporaryTTSLoginInfo() }
                    await replaceRuleLibrary.load()
                    if shouldResume {
                        if let lastURL = defaults.string(forKey: ReadingActivityModel.lastReadingBookKey) {
                            startupBook = bookLibrary.books.first { $0.bookUrl == lastURL }
                        } else {
                            startupBook = bookLibrary.books.filter { $0.durChapterTime > 0 }
                                .max { $0.durChapterTime < $1.durChapterTime }
                        }
                        if startupBook?.isPrivate == true { startupBook = nil }
                        recoveredConfiguration = true
                    }
                    if !ProcessInfo.processInfo.arguments.contains("-uiDemo"),
                       bookLibrary.errorMessage == nil, sourceLibrary.notice?.title != "无法读取书源" {
                        await BookDownloadModel.shared.restore(books: bookLibrary.books) { [weak sourceLibrary] id in
                            sourceLibrary?.sources.first { $0.id == id }
                        } book: { [weak bookLibrary] url in
                            bookLibrary?.books.first { $0.bookUrl == url }
                        }
                        if UIApplication.shared.applicationState == .active { BookDownloadModel.shared.foreground() }
                        if UIApplication.shared.applicationState == .background { BookDownloadModel.shared.background() }
                    }
                    await readingActivity.load()
                    await rssLibrary.load()
                    await ruleSubscriptions.load()
                    if !ProcessInfo.processInfo.arguments.contains("-uiDemo") {
                        await ICloudSyncModel.shared.attach(bookLibrary, sources: sourceLibrary, rules: replaceRuleLibrary,
                            rss: rssLibrary, subscriptions: ruleSubscriptions, activity: readingActivity)
                        cloudAttached = true
                    }
                    startupCheckReady = true
                    if UserDefaults.standard.bool(forKey: "auto_refresh") {
                        await bookLibrary.checkForUpdates(
                            sources: sourceLibrary.sources,
                            onlyRead: UserDefaults.standard.bool(forKey: "onlyUpdateRead"),
                            reportsResult: false
                        )
                    }
                    await ruleSubscriptions.checkAutomaticUpdates(bookSources: sourceLibrary, rssSources: rssLibrary, replaceRules: replaceRuleLibrary)
                }
                .onReceive(bookLibrary.bookChanges.receive(on: RunLoop.main)) { _ in
                    if cloudAttached { ICloudSyncModel.shared.localStateChanged() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
                    if cloudAttached { ICloudSyncModel.shared.localStateChanged() }
                }
                .onReceive(sourceLibrary.$sources) { _ in refreshCloudConfiguration() }
                .onReceive(replaceRuleLibrary.$rules) { _ in refreshCloudConfiguration() }
                .onReceive(rssLibrary.$sources) { _ in refreshCloudConfiguration() }
                .onReceive(ruleSubscriptions.$values) { _ in refreshCloudConfiguration() }
                .onReceive(readingActivity.$bookmarks) { _ in refreshCloudConfiguration() }
                .onReceive(readingActivity.$readRecords) { _ in refreshCloudConfiguration() }
                .onReceive(bookLibrary.$groups) { _ in
                    if cloudAttached { ICloudSyncModel.shared.localStateChanged() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .legadoConfigurationChanged).receive(on: RunLoop.main)) { _ in
                    refreshCloudConfiguration()
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .background {
                        wasBackgrounded = true
                        flushDiagnosticsInBackground()
                    }
                    if phase == .active, wasBackgrounded {
                        wasBackgrounded = false
                        if startupCheckReady, UserDefaults.standard.bool(forKey: "auto_refresh") {
                            Task { await bookLibrary.checkOnForeground(sources: sourceLibrary.sources) }
                        }
                    }
                    guard recoveredConfiguration else { return }
                    if phase == .active { BookDownloadModel.shared.foreground() }
                    if phase == .background { BookDownloadModel.shared.background() }
                    if cloudAttached, phase == .active { Task {
                        await ICloudSyncModel.shared.refreshConfiguration()
                        await ICloudSyncModel.shared.synchronize()
                    } }
                }
                .onOpenURL { url in
                    Task {
                        while !recoveredConfiguration, recoveryError == nil, !Task.isCancelled {
                            try? await Task.sleep(nanoseconds: 20_000_000)
                        }
                        guard recoveredConfiguration, !Task.isCancelled else { return }
                        if url.scheme?.lowercased() == "legado", url.host?.lowercased() == "import",
                           url.path.lowercased() == "/httptts" {
                            pendingTTSImport = .init(input: url.absoluteString)
                            return
                        }
                        if url.isFileURL, url.pathExtension.lowercased() == "json" {
                            let accessing = url.startAccessingSecurityScopedResource()
                            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                            if let data = try? Data(contentsOf: url), (try? HttpTTS.decodeImport(data)) != nil,
                               let text = String(data: data, encoding: .utf8) {
                                pendingTTSImport = .init(input: text)
                                return
                            }
                        }
                        if url.isFileURL && url.pathExtension.lowercased() == "txt" {
                            pendingTXTImport = LocalBookImportFile(url: url)
                            return
                        }
                        if url.isFileURL && url.pathExtension.lowercased() == "epub" {
                            let file = LocalBookImportFile(url: url)
                            await bookLibrary.load()
                            await bookLibrary.importPickedLocalFiles([file])
                            if let error = bookLibrary.errorMessage {
                                sourceLibrary.notice = .init(kind: .error, title: "导入失败", detail: error)
                            }
                            return
                        }
                        await sourceLibrary.load()
                        if url.scheme?.lowercased() == "legado", url.path.lowercased() == "/replacerule" {
                            await replaceRuleLibrary.load()
                            await replaceRuleLibrary.importText(url.absoluteString)
                            if let notice = replaceRuleLibrary.notice {
                                sourceLibrary.notice = .init(kind: notice.kind == .error ? .error : .success, title: notice.title, detail: notice.detail)
                                replaceRuleLibrary.notice = nil
                            }
                        } else { await sourceLibrary.handleDeepLink(url) }
                    }
                }
                .fullScreenCover(item: $replaceRuleLibrary.pendingImport) { review in
                    ReplaceRuleImportReviewView(review: review)
                        .environmentObject(replaceRuleLibrary)
                }
                .sheet(item: $pendingTTSImport) { request in
                    HttpTTSImportView(input: request.input, library: ttsLibrary)
                }
                .sheet(item: $pendingTXTImport) { file in
                    TXTChapterPreviewView(file: file).environmentObject(bookLibrary)
                }
        }
    }

    private func refreshCloudConfiguration() {
        guard cloudAttached else { return }
        Task { await ICloudSyncModel.shared.refreshConfiguration() }
    }
}

final class LegadoAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ReaderScreenOrientation.supportedOrientations
    }
}
