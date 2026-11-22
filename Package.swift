// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LegadoIOS",
    platforms: [
        .iOS(.v15),
        .macOS(.v14)
    ],
    products: [
        .library(name: "LegadoCore", targets: ["LegadoCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.13.5"),
        .package(url: "https://github.com/tid-kijyun/Kanna.git", exact: "6.1.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")
    ],
    targets: [
        .target(
            name: "LegadoCore",
            dependencies: [
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "Kanna", package: "Kanna"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            linkerSettings: [
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("CryptoKit"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "LegadoCoreTests",
            dependencies: ["LegadoCore", .product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.copy("Fixtures")]
        ),
        .target(
            name: "LegadoAppModels",
            dependencies: ["LegadoCore"],
            path: "App/Features",
            exclude: [
                "Explore", "TTS", "Settings", "Search/SearchView.swift",
                "Activity/CacheManagementView.swift", "Activity/FileManagementView.swift", "Activity/ReadingHistoryView.swift", "Activity/ReadingStatisticsView.swift",
                "RSS/RSSAddBookView.swift", "RSS/RSSSourceDebugView.swift", "RSS/RSSSourceEditorView.swift", "RSS/RSSViews.swift", "RSS/RSSWebReaderView.swift",
                "Sources/SourceManagementView.swift", "Sources/SourceCheckViews.swift", "Sources/SourceDebugView.swift", "Sources/SourceLoginView.swift", "Sources/SourceEditorView.swift",
                "Rules/ReplaceRuleManagementView.swift", "Rules/ReplaceRuleImportReviewView.swift", "Rules/ReplaceRuleEditorView.swift", "Rules/RuleSubscriptionView.swift", "Rules/TxtTocRuleManagementView.swift", "Rules/Editor",
                "Books/BookshelfView.swift", "Books/BookshelfSelection.swift", "Books/PrivateBookshelfView.swift", "Books/BookDownloadView.swift", "Books/BookDownloadManagementView.swift", "Books/BookDetailView.swift", "Books/LocalBookDetailView.swift", "Books/SourceSwitchView.swift",
                "Reader/TOCChapterTable.swift", "Reader/ReaderAppearance.swift", "Reader/ReaderInteractions.swift", "Reader/ReaderSpeechController.swift", "Reader/ReaderSpeechSupport.swift", "Reader/ReaderSupport.swift",
                "Reader/EPUBReaderView.swift", "Reader/EPUBIllustrationsView.swift", "Reader/ReaderTextView.swift", "Reader/ReaderScrollCell.swift", "Reader/ReaderScrollView.swift", "Reader/ReaderView.swift"
            ],
            sources: [
                "Activity/ReadingActivityModel.swift", "RSS/RSSLibraryModel.swift",
                "Rules/RuleSubscriptionModel.swift",
                "Sources/SourceLibraryModel.swift", "Sources/SourceCheck.swift", "Rules/ReplaceRuleLibraryModel.swift", "Search/SearchViewModel.swift",
                "Books/BookshelfUpdates.swift", "Books/BookLibraryModel.swift", "Books/BookDetailViewModel.swift", "Books/BookDownloadModel.swift", "Books/BookDownloadQueue.swift",
                "Books/BookshelfBatchModel.swift", "Books/BookshelfReadViewModel.swift", "Reader/ReaderViewModel.swift", "Reader/ReaderSpeechTimer.swift", "Reader/SpeechClutter.swift", "Reader/ReaderSpeechProgress.swift", "Reader/ReaderSpeechBuffer.swift", "Reader/ReaderTextRules.swift", "Reader/ReaderChapterPresentation.swift"
            ]
        ),
        .testTarget(
            name: "LegadoAppModelsTests",
            dependencies: ["LegadoAppModels", "LegadoCore", .product(name: "ZIPFoundation", package: "ZIPFoundation")]
        )
    ]
)
