import XCTest

@MainActor
final class LiveReadingFlowUITests: XCTestCase {
    let app: XCUIApplication = {
        let app = XCUIApplication()
        // Xcode's runtime-issue callback can crash on Network.framework's log
        // quarantine with thousands of failing hosts. Keep server testing active.
        app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        // 启动时清理上一次测试从正文选字创建的净化规则，避免残留规则改写真实书正文。
        app.launchEnvironment["LEGADO_UI_TEST_RULE_PREFIX"] = "CodexSelectedTextAcceptance"
        return app
    }()

    var realBookOnShelf: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "家父汉高祖、历史系之狼")).firstMatch
    }

    func testSearchLatencyAndCachedQuery() throws {
        guard ProcessInfo.processInfo.environment["LEGADO_SEARCH_UI_BENCHMARK"] == "1" else {
            throw XCTSkip("Use the LegadoSearchPerformanceUITests scheme with the imported catalog")
        }
        continueAfterFailure = false
        app.launchArguments = ["-uiDemoTab", "search", "-uiAutomationSearch", "家父汉高祖", "-themeMode", "1"]
        let started = Date()
        app.launch()
        let exact = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "家父汉高祖", "历史系之狼")).firstMatch
        XCTAssertTrue(exact.waitForExistence(timeout: 90))
        print("[SearchPerformance] launch_to_exact_seconds=\(Date().timeIntervalSince(started))")
        attach("all-sources-search-latency")
        app.buttons["搜索选项"].tap()
        if app.buttons["停止搜索"].exists { app.buttons["停止搜索"].tap() }
        let search = app.textFields["书名或作者"]
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "家父汉")
        let repeated = Date()
        search.typeText("\n")
        XCTAssertTrue(app.segmentedControls["search.sort"].waitForExistence(timeout: 10))
        XCTAssertTrue(exact.exists)
        print("[SearchPerformance] cached_query_to_result_seconds=\(Date().timeIntervalSince(repeated))")
        attach("cached-search-result")
        exact.tap()
        XCTAssertTrue(app.navigationBars["书籍详情"].waitForExistence(timeout: 10))
        attach("detail-from-running-search")
    }

    func testImportSearchDetailReadSwitchAndResume() throws {
        guard ProcessInfo.processInfo.environment["LEGADO_LIVE_UI_TESTS"] == "1" else {
            throw XCTSkip("Use the LegadoLiveReadingUITests scheme for real-server testing")
        }
        continueAfterFailure = false
        defer {
            if (testRun?.failureCount ?? 0) > 0 {
                attach("failure")
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "failure-accessibility-tree"
                tree.lifetime = .keepAlways
                add(tree)
            }
        }
        app.launchArguments = ["-uiDemoTab", "search", "-uiAutomationSearch", "家父汉高祖", "-pageAnim", "0", "-themeMode", "1"]
        app.launch()
        XCTAssertTrue(app.navigationBars["搜索"].waitForExistence(timeout: 30))
        app.buttons["搜索选项"].tap()
        app.buttons["书源管理"].tap()
        XCTAssertTrue(app.navigationBars["书源"].waitForExistence(timeout: 10))
        app.buttons["添加书源"].firstMatch.tap()
        app.buttons["链接或 JSON"].tap()
        let url = app.textFields["https://example.com/sources.json"]
        XCTAssertTrue(url.waitForExistence(timeout: 10))
        url.tap()
        url.typeText("https://raw.githubusercontent.com/tickmao/Novel/master/sources/legado/full.json")
        app.navigationBars["导入书源"].buttons["导入"].tap()
        XCTAssertTrue(app.navigationBars["书源导入预检"].waitForExistence(timeout: 120))
        app.navigationBars["书源导入预检"].buttons["选择"].coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        app.buttons["全选"].tap()
        attach("01-import-preview")
        XCTAssertTrue(app.navigationBars["书源导入预检"].buttons["导入"].isEnabled)
        app.navigationBars["书源导入预检"].buttons["导入"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["globalToast"].waitForExistence(timeout: 90))
        attach("02-import-completed")
        app.navigationBars["书源"].buttons["返回"].tap()
        selectSearchSource("https://www.aixiaxsw.com")
        let search = app.textFields["书名或作者"]
        search.tap()
        search.typeText("\n")
        let title = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "家父汉高祖", "历史系之狼")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 90))
        attach("03-search")
        title.tap()
        XCTAssertTrue(app.navigationBars["书籍详情"].waitForExistence(timeout: 10))
        let start = app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch
        waitUntil("Readable directory", timeout: 90) { start.exists && start.isEnabled }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "历史系之狼")).firstMatch.exists)
        attach("04-detail")
        if app.buttons["换到此来源"].exists {
            let changeSource = app.buttons["换到此来源"]
            waitUntil("Candidate available for source switching", timeout: 90) { changeSource.isEnabled }
            changeSource.tap()
            app.alerts.buttons["换源"].tap()
            let failure = app.alerts["换源失败"]
            waitUntil("Source switch result", timeout: 120) { self.app.buttons["已在书架"].exists || failure.exists }
            XCTAssertFalse(failure.exists, failure.debugDescription)
        } else if app.buttons["加入书架"].exists {
            app.buttons["加入书架"].tap()
            XCTAssertTrue(app.buttons["已在书架"].waitForExistence(timeout: 10))
        }
        if app.buttons["继续阅读"].exists {
            let firstChapter = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "这娃一点也不像朕")).firstMatch
            XCTAssertTrue(firstChapter.exists)
            firstChapter.tap()
        } else {
            start.tap()
        }
        waitForBody(containing: "这娃一点也不像朕")
        attach("05-reading")
        let readingText = app.textViews["reader.text"].value as? String ?? ""
        // 朗读设置入口在朗读控制条上，"更多"菜单里没有。
        showReaderMenu()
        app.buttons["朗读"].tap()
        XCTAssertTrue(app.buttons["朗读设置"].waitForExistence(timeout: 10))
        app.buttons["朗读设置"].tap()
        XCTAssertTrue(app.staticTexts["朗读设置"].waitForExistence(timeout: 10))
        let previewText = app.textFields["speech.previewText"]
        XCTAssertTrue(previewText.waitForExistence(timeout: 10))
        let excerpt = previewText.value as? String ?? ""
        XCTAssertGreaterThan(excerpt.count, 20)
        let bodyWithoutWhitespace = readingText.components(separatedBy: .whitespacesAndNewlines).joined()
        let excerptWithoutWhitespace = excerpt.components(separatedBy: .whitespacesAndNewlines).joined()
        XCTAssertTrue(bodyWithoutWhitespace.contains(String(excerptWithoutWhitespace.prefix(40))))
        XCTAssertNotEqual(app.staticTexts["speech.rateValue"].label, "0.0×")
        let preview = app.buttons["speech.preview"]
        for _ in 0..<4 {
            if preview.isHittable { break }
            app.swipeUp()
        }
        preview.tap()
        waitUntil("Real chapter speech preview", timeout: 15) { preview.label.contains("停止试听") }
        attach("05a-real-chapter-speech-settings")
        preview.tap()
        app.buttons["返回"].firstMatch.tap()
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.23)).tap()
        showReaderMenu()
        let chapterProgress = app.sliders["reader.chapterProgress"]
        XCTAssertTrue(chapterProgress.exists)
        chapterProgress.adjust(toNormalizedSliderPosition: 0.5)
        showReaderMenu()
        app.buttons["下一章"].tap()
        waitForBody(containing: "隔壁家的太子")
        attach("06-next-chapter")
        showReaderMenu()
        app.buttons["换源"].tap()
        XCTAssertTrue(app.navigationBars["为《家父汉高祖》换源"].waitForExistence(timeout: 10))
        let firstVerified = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "sourceSwitch.candidate.", "历史系之狼", "目录和当前章节正文可读"
        )).firstMatch
        XCTAssertTrue(firstVerified.waitForExistence(timeout: 180))
        let replacement = app.buttons[firstVerified.identifier]
        // 候选标签以"、"或", "分隔，首段为书源名。
        let replacementName = String(replacement.label.components(separatedBy: CharacterSet(charactersIn: "、,")).first ?? "").trimmingCharacters(in: .whitespaces)
        XCTAssertFalse(replacementName.isEmpty)
        XCTAssertTrue(replacement.isEnabled)
        attach("07-source-candidates")
        replacement.tap()
        waitUntil("Source switch sheet dismissed", timeout: 90) {
            !self.app.navigationBars["为《家父汉高祖》换源"].exists
        }
        waitForBody(containing: "隔壁家的太子")
        showReaderMenu()
        let changeSource = app.buttons["reader.changeSource"]
        for _ in 0..<20 where changeSource.value as? String != replacementName { Thread.sleep(forTimeInterval: 1) }
        XCTAssertEqual(changeSource.value as? String, replacementName, "Replacement source active")
        attach("08-switched-reading")
        app.buttons["返回"].tap()
        app.terminate()
        app.launchArguments = ["-pageAnim", "0", "-themeMode", "1"]
        app.launch()
        let resume = realBookOnShelf
        XCTAssertTrue(resume.waitForExistence(timeout: 30))
        resume.tap()
        waitForBody(containing: "隔壁家的太子")
        showReaderMenu()
        XCTAssertEqual(app.buttons["reader.changeSource"].value as? String, replacementName)
        attach("09-resumed-reading")
    }

    func testBookshelfPullToRefreshReportsUpdate() throws {
        app.launchArguments = ["-defaultHomePage", "bookshelf", "-themeMode", "1"]
        app.launch()
        XCTAssertTrue(realBookOnShelf.waitForExistence(timeout: 30))
        let top = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.85)))
        let toast = app.descendants(matching: .any)["globalToast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 120))
        XCTAssertFalse(app.alerts["书架更新"].exists)
        attach("bookshelf-pull-refresh")
    }

    func testRealBookSpreadTapsAndLiveChapterScrubbing() throws {
        guard ProcessInfo.processInfo.environment["LEGADO_LIVE_UI_TESTS"] == "1" else {
            throw XCTSkip("Use the imported real book with the LegadoLiveReadingUITests scheme")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        for mode in [0, 1, 3] {
            app.terminate()
            app.launchArguments = ["-pageAnim", String(mode), "-textSize", "32", "-themeMode", "1", "-screenOrientation", "0"]
            app.launch()
            let resume = realBookOnShelf
            XCTAssertTrue(resume.waitForExistence(timeout: 30))
            resume.tap()
            let body = mode == 3 ? app.collectionViews["reader.continuous"] : app.textViews["reader.text"]
            XCTAssertTrue(body.waitForExistence(timeout: 30))
            if mode != 3 { XCTAssertGreaterThan((body.value as? String ?? "").count, 500) }
            showReaderMenu()
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "家父汉高祖")).firstMatch.exists)
            let progress = app.sliders["reader.chapterProgress"]
            progress.adjust(toNormalizedSliderPosition: 0)
            let start = progress.value as? String
            body.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()

            if mode != 3, XCUIDevice.shared.supportsPointerInteraction {
                // The inner edges of both leaves open the menu, including its top and bottom.
                for point in [CGVector(dx: 0.45, dy: 0.15), CGVector(dx: 0.55, dy: 0.85)] {
                    body.coordinate(withNormalizedOffset: point).tap()
                    XCTAssertTrue(app.buttons["换源"].waitForExistence(timeout: 5))
                    XCTAssertEqual(progress.value as? String, start)
                    body.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
                }
            }
            if mode != 3 {
                body.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()
                showReaderMenu()
                XCTAssertNotEqual(progress.value as? String, start)
                body.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
                body.coordinate(withNormalizedOffset: .init(dx: 0.05, dy: 0.5)).tap()
                showReaderMenu()
                XCTAssertEqual(progress.value as? String, start)
            }

            showReaderMenu()
            // The recording includes a slow drag and a hold before release for live-preview review.
            progress.coordinate(withNormalizedOffset: .init(dx: 0.02, dy: 0.5))
                .press(forDuration: 0.2,
                       thenDragTo: progress.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 2)
            XCTAssertNotEqual(progress.value as? String, start)
            attach("real-book-live-chapter-scrub-mode-\(mode)")
        }
    }

    func testRealBookBookmarkDrawerJumpsToSavedPage() throws {
        guard ProcessInfo.processInfo.environment["LEGADO_LIVE_UI_TESTS"] == "1" else { throw XCTSkip("Requires the imported real book") }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let drawer = app.otherElements["reader.toc.drawer"]
        let toc = drawer.buttons["reader.contents.tab.toc"]
        let bookmarks = drawer.buttons["reader.contents.tab.bookmarks"]
        let second = "第002章 隔壁家的太子"
        let third = "第003章 大小无赖"
        let body = app.textViews["reader.text"].firstMatch
        let footer = app.staticTexts["reader.footerRight"]
        let bookmark = app.buttons["书签"]
        let close = drawer.buttons["关闭"]

        func launch(light: Bool = false) {
            app.launchArguments = ["-defaultHomePage", "bookshelf", "-screenOrientation", "1",
                                   "-pageAnim", "0", "-tipFooterRight", "4",
                                   "-themeMode", light ? "1" : "2", "-readerTheme", light ? "whitePaper" : "pureBlack"]
            app.launch()
            let resume = realBookOnShelf
            XCTAssertTrue(resume.waitForExistence(timeout: 20))
            resume.tap()
            XCTAssertTrue(body.waitForExistence(timeout: 30))
        }

        func openDrawer() {
            showReaderMenu()
            XCTAssertEqual(app.buttons["reader.changeSource"].value as? String, "笔趣阁")
            app.buttons["目录"].tap()
            XCTAssertTrue(drawer.waitForExistence(timeout: 5))
            XCTAssertTrue(toc.isSelected)
        }

        func row(_ chapter: String) -> XCUIElement {
            drawer.buttons.containing(.staticText, identifier: chapter).firstMatch
        }

        func selectChapter(_ chapter: String) {
            openDrawer()
            row(chapter).tap()
            waitForBody(containing: chapter)
        }

        func addBookmark() {
            showReaderMenu()
            XCTAssertEqual(bookmark.value as? String, "添加当前位置")
            bookmark.tap()
            waitUntil("Bookmark saved", timeout: 5) { bookmark.value as? String == "已添加" }
        }

        launch()
        selectChapter(second)
        openDrawer()
        XCTAssertFalse(drawer.staticTexts["可下载"].exists)
        if !row(second).staticTexts["已下载"].exists {
            drawer.buttons["下载章节"].tap()
            app.segmentedControls.buttons["从当前章起"].tap()
            let count = app.textFields["download.chapterCount"]
            count.tap()
            count.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (count.value as? String ?? "").count) + "1")
            app.buttons["收起键盘"].tap()
            app.buttons["download.start"].tap()
            waitUntil("Chapter downloaded", timeout: 90) {
                self.app.descendants(matching: .any)["download.progress"].value as? String == "1/1"
            }
            app.buttons["完成"].tap()
            openDrawer()
        }
        XCTAssertTrue(row(second).staticTexts["已下载"].exists)
        attach("toc-tab")
        bookmarks.tap()
        XCTAssertTrue(bookmarks.isSelected)
        XCTAssertTrue(drawer.staticTexts["还没有书签"].exists, "Run with no saved bookmarks for this test book")
        XCTAssertFalse(drawer.textFields["搜索章节"].exists)
        XCTAssertFalse(drawer.buttons["筛选章节"].exists)
        close.tap()
        addBookmark()

        selectChapter(third)
        app.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.45)).tap()
        waitUntil("Chapter three, page two", timeout: 10) { footer.exists && footer.label.hasPrefix("2/") }
        let savedPage = footer.label
        addBookmark()
        selectChapter(second)

        app.terminate()
        launch(light: true)
        openDrawer()
        bookmarks.tap()
        XCTAssertTrue(drawer.staticTexts["2 个书签"].exists)
        Thread.sleep(forTimeInterval: 0.25) // 等待 0.2 秒的标签切换动画完成后截图。
        attach("bm-list-light")

        app.terminate()
        launch()
        openDrawer()
        bookmarks.tap()
        XCTAssertTrue(drawer.staticTexts["2 个书签"].exists)
        XCTAssertTrue(row(second).staticTexts["· 本章"].exists)
        XCTAssertLessThan(row(second).frame.minY, row(third).frame.minY)
        attach("bm-list")
        drawer.swipeLeft()
        XCTAssertFalse(drawer.exists)
        openDrawer()
        bookmarks.tap()
        row(third).tap()
        XCTAssertFalse(drawer.exists)
        waitUntil("Jump to the bookmarked page of chapter three", timeout: 30) {
            footer.exists && footer.label == savedPage && (body.value as? String ?? "").contains(third)
        }
        attach("bm-jump")
        showReaderMenu()
        XCTAssertEqual(bookmark.value as? String, "已添加")
        openDrawer()
        bookmarks.tap()
        for (chapter, remaining) in [(third, "1 个书签"), (second, "暂无书签")] {
            row(chapter).press(forDuration: 1)
            let delete = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "删除书签")).firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            if chapter == third { attach("bm-delete") }
            delete.tap()
            XCTAssertTrue(drawer.staticTexts[remaining].waitForExistence(timeout: 5))
        }
        XCTAssertTrue(drawer.staticTexts["还没有书签"].exists)
        attach("bm-empty")
        app.coordinate(withNormalizedOffset: .init(dx: 0.96, dy: 0.5)).tap()
        XCTAssertFalse(drawer.exists)
        showReaderMenu()
        XCTAssertEqual(bookmark.value as? String, "添加当前位置")
        selectChapter(second)
        XCTAssertTrue(footer.label.hasPrefix("1/"))
    }

    func testDownloadAndMainInterfaceReview() throws {
        guard ProcessInfo.processInfo.environment["LEGADO_LIVE_UI_TESTS"] == "1" else { throw XCTSkip("Requires the real book and catalog") }
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        let theme = environment["LEGADO_REVIEW_THEME"] ?? "1"
        if ["tail", "compact"].contains(environment["LEGADO_REVIEW_GUIDE"] ?? "") { captureGuidePages(theme: theme); return }
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-themeMode", theme, "-readerTheme", theme == "2" ? "pureBlack" : "whitePaper", "-defaultHomePage", "bookshelf", "-screenOrientation", "0"]
        app.launch()
        for tab in ["书架", "找书", "我的"] {
            let button = app.buttons[tab].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20))
            button.tap()
            let heading = tab
            XCTAssertTrue(app.staticTexts["page.header.\(heading)"].waitForExistence(timeout: 10))
            attach("review-\(theme)-\(tab)")
        }
        app.buttons["书架"].firstMatch.tap()
        let resume = realBookOnShelf
        XCTAssertTrue(resume.waitForExistence(timeout: 20))
        resume.tap()
        XCTAssertTrue(app.textViews["reader.text"].firstMatch.waitForExistence(timeout: 30))
        attach("review-\(theme)-reader-body")
        showReaderMenu()
        attach("review-\(theme)-reader-menu")
        app.buttons["目录"].tap()
        let drawer = app.otherElements["reader.toc.drawer"]
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        XCTAssertLessThan(drawer.frame.width, app.frame.width * 0.9)
        let search = app.textFields["搜索章节"]
        let top = search.frame.minY
        drawer.swipeUp()
        XCTAssertEqual(search.frame.minY, top, accuracy: 1)
        app.buttons["定位当前章节"].tap()
        attach("review-\(theme)-directory")
        app.buttons["下载章节"].tap()
        XCTAssertTrue(app.navigationBars["下载章节"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.segmentedControls.buttons["整本书"].exists)
        app.segmentedControls.buttons["整本书"].tap()
        attach("review-\(theme)-download-whole")
        if let requested = environment["LEGADO_REVIEW_DOWNLOAD_COUNT"], let count = Int(requested), count > 0 {
            app.segmentedControls.buttons["从当前章起"].tap()
            app.buttons["\(count) 章"].tap()
            app.buttons["download.start"].tap()
            waitUntil("Download real chapters", timeout: 150) {
                let progress = self.app.descendants(matching: .any).matching(identifier: "download.progress").firstMatch
                return progress.exists && progress.value as? String == "\(count)/\(count)"
            }
            attach("review-\(theme)-download-complete")
        }
        app.buttons["完成"].tap()
        showReaderMenu()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["更多设置"].waitForExistence(timeout: 5))
        app.buttons["更多设置"].tap()
        XCTAssertGreaterThan(app.scrollViews["reader.settingsForm"].frame.maxY, app.frame.maxY - 90)
        for category in ["文字", "布局", "外观", "翻页"] {
            app.segmentedControls.buttons[category].tap()
            attach("review-\(theme)-settings-\(category)")
        }
        if XCUIDevice.shared.supportsPointerInteraction {
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 0.8) // UIKit can report idle before its rotation animation finishes.
            attach("review-\(theme)-landscape-settings")
            XCUIDevice.shared.orientation = .portrait
            Thread.sleep(forTimeInterval: 0.8)
        }
        app.segmentedControls.buttons["文字"].tap()
        app.buttons["字体与段落"].tap()
        attach("review-\(theme)-typography-advanced")
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2)).tap()
        if environment["LEGADO_REVIEW_GUIDE"] == "1" || environment["LEGADO_REVIEW_PANELS"] == "1" {
            for (entry, name, close) in [("搜索正文", "reader-search", "关闭"), ("书签列表", "reader-bookmarks", "关闭"),
                                         ("自动阅读", "auto-read", "停止"), ("编辑本章正文", "content-editor", "取消")] {
                showReaderMenu(); app.buttons["更多"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); app.buttons[entry].tap()
                XCTAssertTrue(app.buttons[close].waitForExistence(timeout: 10))
                if name == "auto-read" {
                    let toggle = app.buttons["reader.autoToggle"]
                    XCTAssertTrue(app.buttons["reader.autoStop"].isHittable)
                    toggle.tap(); XCTAssertTrue(toggle.label.contains("暂停"))
                    toggle.tap(); XCTAssertTrue(toggle.label.contains("开始"))
                }
                attach("guide-\(theme)-\(name)"); app.buttons[close].tap()
            }
            showReaderMenu(); app.buttons["设置"].tap(); app.buttons["更多设置"].tap(); app.segmentedControls.buttons["翻页"].tap()
            app.buttons["点击区域设置"].tap()
            XCTAssertTrue(app.staticTexts["点击区域设置"].waitForExistence(timeout: 5))
            attach("guide-\(theme)-click-regions"); app.buttons["返回"].firstMatch.tap()
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2)).tap()
            showReaderMenu(); app.buttons["换源"].tap()
            XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout: 10))
            attach("guide-\(theme)-source-switch"); app.buttons["取消"].tap()
        }
        showReaderMenu()
        app.buttons["目录"].tap()
        app.buttons["筛选章节"].tap()
        app.buttons["已下载"].firstMatch.tap()
        waitUntil("Chapter filter menu closes", timeout: 5) { !self.app.buttons["全部章节"].exists }
        attach("review-\(theme)-downloaded-filter")
        app.buttons["关闭"].tap()
        showReaderMenu()
        app.buttons["返回"].tap()
        XCTAssertTrue(realBookOnShelf.waitForExistence(timeout: 10))
        app.buttons["我的"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["page.header.我的"].waitForExistence(timeout: 10))
        let profile = app.scrollViews["profile.scroll"]
        let sources = app.buttons["profile.globe"]
        for _ in 0..<5 {
            if sources.exists && sources.frame.minY > 100 && sources.frame.maxY < app.frame.maxY - 100 { break }
            profile.swipeUp()
        }
        sources.tap()
        XCTAssertTrue(app.navigationBars["书源"].waitForExistence(timeout: 10))
        attach("review-\(theme)-sources")
        app.buttons["返回"].tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        let speech = app.buttons["profile.waveform"]
        for _ in 0..<4 {
            if speech.exists && speech.frame.minY > 100 && speech.frame.maxY < app.frame.maxY - 100 { break }
            profile.swipeDown()
        }
        speech.tap()
        XCTAssertTrue(app.navigationBars["朗读设置"].waitForExistence(timeout: 10))
        attach("review-\(theme)-speech")
        app.buttons["管理朗读服务"].tap()
        XCTAssertTrue(app.navigationBars["朗读服务"].waitForExistence(timeout: 10))
        attach("review-\(theme)-engines")
        app.buttons["返回"].tap()
        XCTAssertTrue(app.navigationBars["朗读设置"].waitForExistence(timeout: 5))
        app.navigationBars["朗读设置"].buttons.firstMatch.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        if ["1", "refresh", "review"].contains(environment["LEGADO_REVIEW_GUIDE"] ?? "") { captureGuidePages(theme: theme) }
    }

    private func captureGuidePages(theme: String) {
        func openProfile() {
            app.terminate()
            app.launchArguments = ["-uiDemoTab", "settings", "-themeMode", theme, "-defaultHomePage", "bookshelf"]
            app.launch()
            XCTAssertTrue(app.scrollViews["profile.scroll"].waitForExistence(timeout: 20))
        }
        func tap(_ label: String) {
            let button = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", label, label)).firstMatch
            for _ in 0..<8 {
                if button.exists && button.isHittable && button.frame.maxY < app.frame.maxY - 70 { break }
                app.swipeUp()
            }
            XCTAssertTrue(button.waitForExistence(timeout: 10), label)
            button.tap()
        }
        func page(_ title: String, _ name: String) {
            XCTAssertTrue(app.navigationBars.matching(identifier: title).firstMatch.waitForExistence(timeout: 15), title)
            attach("guide-\(theme)-\(name)")
        }
        func back() { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        if ["compact", "refresh"].contains(ProcessInfo.processInfo.environment["LEGADO_REVIEW_GUIDE"] ?? "") {
            openProfile(); tap("书架"); tap("更多"); tap("书架分组"); page("书架分组", "book-groups")
            if XCUIDevice.shared.supportsPointerInteraction {
                XCTAssertGreaterThan(app.navigationBars["书架分组"].frame.width, 350)
                XCTAssertGreaterThan(app.navigationBars["书架分组"].frame.width, app.frame.width * 0.90)
            }
            tap("新建"); XCTAssertTrue(app.alerts["新建分组"].waitForExistence(timeout: 5))
            app.alerts["新建分组"].buttons["取消"].tap(); tap("关闭")
            openProfile(); tap("profile.globe"); tap("更多"); tap("管理分组"); page("书源分组", "source-groups"); tap("完成")
            for (action, title, name) in [("链接或 JSON", "导入书源", "source-import")] {
                tap("添加书源"); tap(action); page(title, name); tap("取消")
            }
            for (action, title, name) in [("手动编辑规则", "新建书源", "source-editor"), ("扫码添加", "二维码导入", "source-qr")] {
                tap("添加书源"); tap(action); page(title, name)
                if action == "手动编辑规则" { app.segmentedControls.buttons["JSON"].tap(); attach("guide-\(theme)-source-json") }
                tap("取消")
            }
            openProfile(); tap("profile.waveform"); tap("管理朗读服务"); tap("添加服务"); tap("链接或 JSON")
            page("导入朗读引擎", "speech-import"); tap("取消")
            for (action, title, name) in [("自定义朗读服务", "服务请求", "speech-template"), ("手动编辑规则", "新建在线朗读引擎", "speech-editor")] {
                tap("添加服务"); tap(action); page(title, name); tap("取消")
            }
            openProfile(); tap("profile.slider.horizontal.3"); tap("替换净化"); tap("新建规则")
            page("净化规则", "purification-editor")
            app.segmentedControls.buttons["测试规则"].tap(); attach("guide-\(theme)-purification-test"); tap("取消")
            openProfile(); tap("profile.folder"); tap("TXT 目录规则"); tap("新建")
            page("TXT目录规则", "txt-rule-editor"); tap("取消")
            openProfile(); tap("profile.slider.horizontal.3"); tap("规则订阅"); tap("新建")
            page("规则订阅", "subscriptions-editor"); tap("取消")
        }
        if !["tail", "compact", "refresh", "review"].contains(ProcessInfo.processInfo.environment["LEGADO_REVIEW_GUIDE"] ?? "") {
            for (icon, title, name) in [
                ("clock", "阅读记录", "history"), ("chart.bar", "阅读统计", "statistics"),
                ("bookmark", "书签", "bookmarks"), ("folder", "文件管理", "files"),
                ("gearshape", "启动与书架", "startup"), ("icloud", "同步", "sync"),
                ("internaldrive", "存储空间", "storage"), ("stethoscope", "帮助与诊断", "help"),
                ("info.circle", "关于", "about"), ("slider.horizontal.3", "高级设置", "advanced")
            ] {
                openProfile(); tap("profile.\(icon)"); page(title, name)
                switch name {
                case "files":
                    app.segmentedControls.buttons["缓存正文"].tap(); attach("guide-\(theme)-files-cache")
                    tap("TXT 目录规则"); page("TXT目录规则", "txt-rules")
                    tap("新建"); XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout: 10)); attach("guide-\(theme)-txt-rule-editor")
                case "storage": tap("存储维护"); page("存储维护", "storage-maintenance")
                case "help": tap("日志与诊断"); page("日志与诊断", "diagnostics")
                case "about": tap("开源许可"); page("开源许可", "licenses")
                case "advanced":
                    for (entry, heading, key, create) in [
                        ("替换净化", "净化规则", "purification", "新建规则"),
                        ("规则订阅", "规则订阅", "subscriptions", "新建"),
                        ("网络设置", "网络设置", "network", "")
                    ] {
                        tap(entry); page(heading, key)
                        if !create.isEmpty {
                            tap(create); XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout: 10))
                            attach("guide-\(theme)-\(key)-editor")
                            if key == "purification" {
                                app.segmentedControls.buttons["测试规则"].tap(); attach("guide-\(theme)-purification-test")
                            }
                            app.buttons["取消"].tap()
                        }
                        back()
                    }
                default: break
                }
            }
            openProfile(); tap("profile.globe"); page("书源", "sources")
            for (action, title, name) in [("链接或 JSON", "导入书源", "source-import"),
                                           ("手动编辑规则", "新建书源", "source-editor"),
                                           ("扫码添加", "二维码导入", "source-qr")] {
                tap("添加书源"); tap(action); page(title, name)
                if action == "手动编辑规则" {
                    app.segmentedControls.buttons["JSON"].tap(); attach("guide-\(theme)-source-json")
                }
                app.buttons["取消"].firstMatch.tap()
            }
            tap("更多"); tap("管理分组"); page("书源分组", "source-groups")
            app.buttons["完成"].tap()
            let firstSource = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "错层" )).firstMatch
            let sourceSearch = app.textFields.firstMatch
            sourceSearch.tap(); sourceSearch.typeText("错层")
            XCTAssertTrue(firstSource.waitForExistence(timeout: 10)); firstSource.tap()
            XCTAssertTrue(app.buttons["编辑"].waitForExistence(timeout: 10)); attach("guide-\(theme)-source-detail")
            tap("运行端到端调试"); page("书源调试", "source-debug")
            openProfile(); tap("profile.waveform"); page("朗读设置", "speech")
            tap("更多播放设置"); page("播放设置", "speech-playback"); back()
            tap("管理朗读服务"); page("朗读服务", "engines")
            for (action, title, name) in [("自定义朗读服务", "服务请求", "speech-template"),
                                          ("链接或 JSON", "导入朗读引擎", "speech-import"),
                                          ("手动编辑规则", "新建在线朗读引擎", "speech-editor")] {
                tap("添加服务"); tap(action); page(title, name)
                app.buttons["取消"].firstMatch.tap()
            }
            openProfile(); tap("书架"); tap("更多"); tap("书架分组"); page("书架分组", "book-groups")
            let groupBar = app.navigationBars["书架分组"]
            if XCUIDevice.shared.supportsPointerInteraction {
                XCTAssertGreaterThan(groupBar.frame.width, app.frame.width * 0.90)
                XCTAssertGreaterThan(groupBar.frame.width, 350)
            } else {
                // Phone sheets use the full available width.
                XCTAssertTrue(app.buttons["新建"].isHittable)
            }
            tap("新建")
            XCTAssertTrue(app.alerts["新建分组"].waitForExistence(timeout: 5))
            app.alerts["新建分组"].buttons["取消"].tap()
            app.buttons["关闭"].tap()
        }
        openProfile(); tap("找书"); tap("explore.search"); page("搜索", "search-empty")
        let cancelSearch = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        if cancelSearch.waitForExistence(timeout: 2) { cancelSearch.tap() }
        tap("search.options"); tap("分组或书源"); page("分组或书源", "search-filter")
        app.segmentedControls.buttons["书源"].tap(); XCTAssertTrue(app.segmentedControls.buttons["书源"].isSelected); attach("guide-\(theme)-search-source-filter")
        app.navigationBars.matching(identifier: "分组或书源").firstMatch.buttons.matching(identifier: "取消").firstMatch.tap()
        let sidebar = app.otherElements["explore.sidebar"]
        if !sidebar.exists { back() }
        tap("按书源浏览"); page("按书源浏览", "browse-sources")
        if !sidebar.exists { back() }
        tap("RSS 订阅"); page("RSS", "rss")
        for label in ["收藏", "记录"] {
            let segment = app.segmentedControls.buttons[label]
            segment.tap()
            XCTAssertTrue(segment.isSelected)
            attach("guide-\(theme)-rss-\(label)")
        }
        app.segmentedControls.buttons["订阅"].tap(); tap("RSS操作"); tap("新建RSS源")
        page("新建RSS源", "rss-editor")
        if sidebar.exists {
            app.navigationBars.matching(identifier: "新建RSS源").firstMatch.buttons.firstMatch.tap()
            tap("explore.search")
            let history = app.buttons["家父汉高祖"].firstMatch
            XCTAssertTrue(history.waitForExistence(timeout: 10)); history.tap()
        } else {
            app.terminate()
            app.launchArguments = ["-uiDemoTab", "search", "-uiAutomationSearch", "家父汉高祖", "-themeMode", theme]
            app.launch()
        }
        let exact = app.buttons.containing(.staticText, identifier: "家父汉高祖").containing(.staticText, identifier: "历史系之狼").firstMatch
        XCTAssertTrue(exact.waitForExistence(timeout: 90))
        attach("guide-\(theme)-search-results")
        exact.tap()
        XCTAssertTrue(app.navigationBars["书籍详情"].waitForExistence(timeout: 15))
        waitUntil("Book detail settles", timeout: 90) {
            !self.app.staticTexts["正在解析目录…"].exists && !self.app.staticTexts["当前源不可用，正在自动寻找可用源…"].exists
        }
        attach("guide-\(theme)-book-detail")
        if sidebar.exists {
            XCTAssertGreaterThan(sidebar.frame.width, 200)
            let read = app.buttons.matching(NSPredicate(format: "label IN %@", ["开始阅读", "继续阅读"])).firstMatch
            XCTAssertTrue(read.waitForExistence(timeout: 10)); read.tap()
            XCTAssertTrue(app.textViews["reader.text"].firstMatch.waitForExistence(timeout: 45))
            waitUntil("Reading hides the find sidebar", timeout: 5) { !sidebar.exists || !sidebar.isHittable || sidebar.frame.width < 1 }
            XCTAssertGreaterThan(app.textViews["reader.text"].firstMatch.frame.width, app.frame.width * 0.75)
            attach("guide-\(theme)-find-reader-immersive")
            showReaderMenu(); app.buttons["返回"].tap()
            waitUntil("Returning restores the find sidebar", timeout: 5) { sidebar.isHittable && sidebar.frame.width > 200 }
        }
    }

    private func selectSearchSource(_ sourceID: String) {
        app.buttons["搜索选项"].tap()
        if app.buttons["停止搜索"].exists {
            app.buttons["停止搜索"].tap()
            app.buttons["搜索选项"].tap()
        }
        app.buttons["分组或书源"].tap()
        app.segmentedControls.buttons["书源"].tap()
        let filter = app.textFields["筛选书源"]
        filter.tap()
        filter.typeText(sourceID)
        let source = app.staticTexts[sourceID].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        source.tap()
        app.buttons["确定"].tap()
    }

    private func waitForBody(containing chapter: String) {
        let body = app.textViews["reader.text"]
        waitUntil("Body of \(chapter)", timeout: 90) {
            guard body.exists, body.isHittable else { return false }
            let value = body.value as? String ?? ""
            return value.contains(chapter) && value.count > 500
        }
        let value = body.value as? String ?? ""
        XCTAssertGreaterThan(value.components(separatedBy: "\n").count, 5)
        XCTAssertFalse(value.contains("<p>"))
        XCTAssertFalse(value.contains(#"\r\n"#))
    }

    func showReaderMenu() {
        if !app.buttons["换源"].exists {
            if app.buttons["reader.failureMenu"].exists {
                app.buttons["reader.failureMenu"].tap()
            } else {
                let continuous = app.collectionViews["reader.continuous"]
                let surface = continuous.exists ? continuous : app.textViews["reader.text"]
                surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        XCTAssertTrue(app.buttons["换源"].waitForExistence(timeout: 10))
    }

    func waitUntil(_ name: String, timeout: TimeInterval, condition: @escaping () -> Bool) {
        let ready = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
        ready.expectationDescription = name
        wait(for: [ready], timeout: timeout)
    }

    func attach(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

}
