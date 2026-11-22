import SwiftUI
import UIKit

extension ReaderView {
    var isAppDark: Bool {
        resolvedStyle.isDark
    }

    var resolvedStyle: ReaderStylePreset {
        guard themeMode != "3", night.mode != .manual else {
            return ReaderStylePreset.resolve(theme, themeMode: themeMode, colorScheme: appColorScheme)
        }
        let dark = night.mode == .system ? UIScreen.main.traitCollection.userInterfaceStyle == .dark
            : ReaderNightMode.isNight(at: night.clock, start: night.start, end: night.end)
        return ReaderStylePreset.resolve(dark ? night.lastDark : night.lastLight, themeMode: dark ? "2" : "1", colorScheme: appColorScheme)
    }


    var readerCanvas: some View {
        ZStack {
            backgroundColor.ignoresSafeArea(.container).animation(.easeInOut(duration: 0.25), value: resolvedStyle.id)
            if let image = activeBackgroundImage ?? activePaperTile {
                GeometryReader { geometry in
                    Group {
                        if readerPaper == .photo {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            Image(uiImage: image).resizable(resizingMode: .tile)
                        }
                    }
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
        if !usesContinuousReader, model.content.isEmpty && !model.hasLoadedCurrentChapter {
            chapterLoadingView(model.title)
        } else {
            GeometryReader { geometry in
                let twoPages = readerUsesFacingPages(in: geometry.size)
                VStack(spacing: 0) {
                    if headerVisible || (headerMode == 0 && activeSlider?.id.hasPrefix("页眉") == true) {
                        readerTipBar(isHeader: true)
                            .overlay { marginGuides(group: "页眉", top: headerPaddingTop, bottom: headerPaddingBottom, left: headerPaddingLeft, right: headerPaddingRight) }
                    }
                    Group {
                        if !usesContinuousReader, model.hasLoadedCurrentChapter, chapterFailure != nil || model.content.isEmpty {
                            emptyChapterView
                        } else {
                            readerSurface(twoPages: twoPages).modifier(ReaderPinch(reader: self))
                        }
                    }
                        .overlay {
                            if let (checked, total) = sourceLookupProgress {
                                sourceLookupView(checked: checked, total: total)
                            }
                        }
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
                .overlay(alignment: .bottom) { sourceRecoveryErrorOverlay }
                .opacity(!usesContinuousReader && pendingChapter != nil ? 0 : 1)
                .overlay {
                    if !usesContinuousReader, let pendingChapter {
                        chapterLoadingView(pendingChapter.direction < 0 ? model.previousTitle : model.continuationTitle)
                    }
                }
            }
        }
    }

    func chapterLoadingView(_ title: String, error: String? = nil) -> some View {
        VStack(spacing: 16) {
            Text(title).font(.system(size: 20, weight: .semibold)).lineLimit(1)
            if let error {
                Text(error).font(.system(size: 15)).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    quickCapsule("重试", width: 112, action: retryReaderChapter)
                        .accessibilityIdentifier("reader.retryChapter")
                    if model.canEditContent {
                        quickCapsule("换源", width: 112, action: openSourceSwitch)
                            .accessibilityIdentifier("reader.failureChangeSource")
                    }
                }
                .padding(.top, 4)
            } else {
                ProgressView().tint(.secondary)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(foregroundColor)
        .environment(\.colorScheme, resolvedStyle.isDark ? .dark : .light)
        .contentShape(Rectangle())
        .onTapGesture { showsReaderMenu.toggle() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(error == nil ? "reader.chapterLoading" : "reader.chapterFailure")
    }

    @ViewBuilder func readerSurface(twoPages: Bool) -> some View {
        ZStack {
            if usesContinuousReader {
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
                        guard usesContinuousReader else { return }
                        if followsSpeechPosition, speech.isSpeaking || speech.isPaused, index != model.currentIndex { return }
                        if index != model.currentIndex {
                            saveProgress(immediate: true)
                            if model.updateContinuousPosition(chapter: index) {
                                sourceLookup?.task.cancel()
                                otherSourcesFailed = false
                                scrolledChapter = index
                            }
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
        .animation(.easeInOut(duration: 0.2), value: autoReadingActive && pageAnimation != 3 && themeMode != "3")
    }

    private var adjacentPagedChapters: [ReaderScrollChapter] {
        guard !usesContinuousReader else { return [] }
        return [
            model.previousReadableIndex.map { ReaderScrollChapter(id: $0, title: model.previousTitle,
                content: model.previousContent, error: nil) },
            model.nextReadableIndex.map { ReaderScrollChapter(id: $0, title: model.continuationTitle,
                content: model.continuationContent, error: model.continuationChapterError) }
        ].compactMap { $0 }
    }

    func readerTextConfiguration(twoPages: Bool = false) -> ReaderTextView {
        ReaderTextView(
            text: readerDisplayText,
            title: model.title,
            previousTitle: model.canGoPrevious ? model.previousTitle : nil,
            previousText: usesContinuousReader ? model.previousContent : "",
            isPreviousReady: model.isPreviousWindowReady,
            continuationTitle: model.canGoNext ? model.continuationTitle : nil,
            continuationText: usesContinuousReader || twoPages ? model.continuationContent : "",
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
            pageAnimation: usesContinuousReader ? 3 : pageAnimation,
            isEInkMode: themeMode == "3",
            clickActions: clickActions,
            backgroundColor: .clear,
            foregroundColor: readerTextColor,
            requestedPosition: usesContinuousReader ? readerPosition : model.requestedPosition,
            jumpPosition: readerJumpPosition,
            typographyAnchor: quickFontAnchor,
            renderRevision: readerRenderRevision,
            chapterRevision: model.chapterLoadGeneration,
            chapterIndex: model.currentIndex,
            usesTwoPages: twoPages,
            spreadStartPosition: spreadStarts[model.currentIndex]
                ?? (model.requestedPosition == Int.max ? 0 : min(model.requestedPosition, model.content.utf16.count)),
            previousSpreadChapter: previousSpreads[model.currentIndex],
            pageBackgroundColor: resolvedStyle.background,
            pageBackgroundImage: activeBackgroundImage ?? activePaperTile,
            tilesPageBackground: activePaperTile != nil,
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
                if usesContinuousReader {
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
                if usesContinuousReader {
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
                guard usesContinuousReader, model.canGoPrevious, model.hasPreviousWindow else { return }
                saveProgress(immediate: true)
                readerPosition = continuousPosition(position, content: model.previousContent)
                readerJumpPosition = nil
                model.promotePrevious(position: readerPosition)
            },
            onEnteredContinuation: { position in
                guard model.canGoNext, model.hasContinuationWindow else { return false }
                if !usesContinuousReader {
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
                titlePreviewOrigin = nil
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
            tapX1: tapX1, tapX2: tapX2, tapY1: tapY1, tapY2: tapY2, scrollsToTop: scrollsToTop, inputActions: inputActions, adjacentPagedChapters: adjacentPagedChapters
        )
    }

    @ViewBuilder var readerMenuDismissOverlay: some View {
        if readerMenuVisible, sourceLookupProgress == nil {
            Color.black
                .opacity(resolvedStyle.isDark ? 0.08 : 0.03)
                .ignoresSafeArea()
                .contentShape(ReaderMenuDismissShape())
                .onTapGesture { showsReaderMenu = false }
                .accessibilityHidden(true)
        }
    }

    func readerUsesFacingPages(in size: CGSize) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && size.width > size.height && !usesContinuousReader
    }

    var readingColumnMaxWidth: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 760 : .greatestFiniteMagnitude
    }

    var adjacentReadiness: Int {
        (model.isPreviousWindowReady ? 1 : 0) | (model.isContinuationWindowReady ? 2 : 0)
    }

    var readerDisplayText: String {
        if !model.content.isEmpty { return model.content }
        if usesContinuousReader {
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


    @ViewBuilder var readerSettingsPanel: some View {
        if showsMoreStyleControls {
            readerStylePanel
        } else {
            ReaderQuickSettingsShell(background: readerChromeBackground, dismiss: { closeReaderSettings() }) {
                quickSettingsRows
            }
            .readingPhotoPicker(isPresented: $showsBackgroundPicker) { data in
                do {
                    let photo = try ReaderBackgroundStore.save(data)
                    guard let prepared = ReaderPhotoBackground(photo) else { throw CocoaError(.fileReadCorruptFile) }
                    backgroundImage = prepared
                    readerPaper = .photo
                } catch {
                    Toast.reportFailure("背景图片设置失败", category: "阅读设置", subject: "背景图片", reason: error.localizedDescription)
                }
            } onError: { error in
                Toast.reportFailure("背景图片设置失败", category: "阅读设置", subject: "背景图片", reason: error.localizedDescription)
            }
            .confirmationDialog("删除背景图片？", isPresented: $confirmsBackgroundDeletion, titleVisibility: .visible) {
                Button("删除图片", role: .destructive) {
                    ReaderBackgroundStore.remove()
                    backgroundImage = nil
                    if readerPaper == .photo { readerPaper = .none }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func closeReaderSettings() {
        if isStylePreview { dismiss() }
        else { showsStyleControls = false }
    }

    private var quickSettingsRows: some View {
        VStack(spacing: 20) {
            quickRow("亮度") {
                HStack(spacing: 8) {
                    ReaderBrightnessTrack(value: readerBrightnessBinding)
                    Toggle(isOn: Binding(get: { followsSystemBrightness }, set: { setFollowsSystemBrightness($0) })) {
                        HStack(spacing: 4) {
                            if followsSystemBrightness { Image(systemName: "checkmark") }
                            Text("跟随系统")
                        }
                        .font(.system(size: 13))
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.plain)
                    .foregroundStyle(followsSystemBrightness ? Color.accentColor : .secondary)
                    .frame(minHeight: 32)
                    .accessibilityIdentifier("reader.systemBrightness")
                }
            }
            quickRow("字号") {
                HStack(spacing: 6) {
                    fontStep(-1, title: "A−", label: "减小字号")
                    Text("\(Int(fontSize))").font(.system(size: 17).monospacedDigit()).frame(width: 44)
                        .accessibilityLabel("当前字号 \(Int(fontSize))")
                        .accessibilityIdentifier("reader.quick.fontSize")
                    fontStep(1, title: "A+", label: "增大字号")
                    quickCapsule(fontPath.isEmpty ? "系统默认" : URL(fileURLWithPath: fontPath).deletingPathExtension().lastPathComponent,
                                 arrow: true) {
                        openMoreStyle(section: 0, expandFont: true)
                    }
                    .frame(maxWidth: 115)
                    .accessibilityLabel("字体，" + (fontPath.isEmpty ? "系统默认" : URL(fileURLWithPath: fontPath).lastPathComponent))
                }
            }
            quickRow("颜色", titleWidth: 34, spacing: 6) {
                GeometryReader { geometry in
                    if geometry.size.width < 8 * 36 {
                        ScrollView(.horizontal, showsIndicators: false) { quickColors.frame(width: 8 * 40) }
                    } else {
                        quickColors
                    }
                }
                .frame(height: 36)
            }
            quickRow("背景") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ReaderPaper.allCases, id: \.self) { paper in
                            paperButton(paper)
                        }
                    }
                }
                .accessibilityIdentifier("reader.quick.paper")
            }
            quickRow("翻页") {
                Picker("翻页方式", selection: $pageAnimation) {
                    ForEach([2, 0, 1, 3, 4], id: \.self) { value in
                        Text(Self.pageAnimationChoices[value].title).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .frame(height: 36)
                .accessibilityIdentifier("reader.quick.pageAnimation")
            }
            quickRow("其他") {
                HStack(spacing: 8) {
                    quickCapsule("间距") { openMoreStyle(section: 1) }
                    quickCapsule("更多设置", arrow: true) { openMoreStyle(section: 0) }
                }
            }
            Button {
                if isAutoReading { isAutoReading = false }
                else { startAutoReading() }
                closeReaderSettings()
            } label: {
                Label(isAutoReading ? "停止自动阅读" : "开启自动阅读",
                      systemImage: isAutoReading ? "stop" : "play")
                    .labelStyle(ReaderTrailingIconLabel())
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.quickSettings")
        .accessibilityAction(.escape) { closeReaderSettings() }
    }

    private var quickColors: some View {
        HStack(spacing: 0) {
            ForEach(ReaderStylePreset.themes) { preset in
                let selected = resolvedStyle.id == preset.id
                Button { selectReaderTheme(preset) } label: {
                    Circle().fill(Color(uiColor: preset.background))
                        .frame(width: 36, height: 36)
                        .overlay {
                            if selected {
                                Circle().strokeBorder(Color(uiColor: .systemBlue), lineWidth: 2)
                                    .padding(-2)
                            } else {
                                Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            nightModeMenu
        }
    }

    private func quickRow<Content: View>(_ title: String, titleWidth: CGFloat = 44, spacing: CGFloat = 12,
                                        @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: spacing) {
            Text(title).font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: titleWidth, alignment: .leading).accessibilityHidden(true)
            content()
        }
    }

    func quickCapsule(_ title: String, arrow: Bool = false, width: CGFloat? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                if arrow { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
            }
            .font(.system(size: width == nil ? 14 : 15))
            .padding(.horizontal, 8)
            .frame(minWidth: width, maxWidth: width ?? .infinity, minHeight: 40)
            .background(.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func fontStep(_ step: Double, title: String, label: String) -> some View {
        let button = quickCapsule(title) {
            if quickFontAnchor == nil { quickFontAnchor = readerPosition }
            fontSize = min(max(fontSize.rounded() + step, 5), 50)
        }
        .disabled(step < 0 ? fontSize <= 5 : fontSize >= 50)
        .accessibilityLabel(label)
        if #available(iOS 17, *) { button.buttonRepeatBehavior(.enabled) }
        else {
            button.simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
                if quickFontRepeater == nil {
                    quickFontRepeater = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        while !Task.isCancelled {
                            if quickFontAnchor == nil { quickFontAnchor = readerPosition }
                            fontSize = min(max(fontSize.rounded() + step, 5), 50)
                            try? await Task.sleep(nanoseconds: 120_000_000)
                        }
                    }
                }
            }.onEnded { _ in
                quickFontRepeater?.cancel()
                quickFontRepeater = nil
            })
            .onDisappear { quickFontRepeater?.cancel(); quickFontRepeater = nil }
        }
    }

    private func openMoreStyle(section: Int, expandFont: Bool = false) {
        styleSection = section
        disclosures.font = expandFont
        showsMoreStyleControls = true
    }

    private func paperButton(_ paper: ReaderPaper) -> some View {
        let selected = readerPaper == paper && (paper != .photo || backgroundImage != nil)
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            if paper == .photo {
                if backgroundImage != nil, readerPaper != .photo {
                    readerPaper = .photo
                } else {
                    showsBackgroundPicker = true
                }
            } else { readerPaper = paper }
        } label: {
            ZStack {
                shape.fill(backgroundColor)
                if paper == .photo, let backgroundImage {
                    Image(uiImage: backgroundImage.image).resizable().scaledToFill()
                } else if paper.tint != nil {
                    ReaderPaperThumbnail(paper: paper, theme: paper == .night ? .night : .defaultTheme)
                }
                HStack(spacing: 3) {
                    if paper == .photo { Image(systemName: "plus") }
                    Text(paper.title)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(paper == .photo && backgroundImage != nil
                                 ? Color(uiColor: (backgroundImage?.foreground ?? resolvedStyle.foreground))
                                 : Color(uiColor: (paper == .night ? ReaderStylePreset.night : paper.tint != nil ? .defaultTheme : resolvedStyle).foreground))
            }
            .frame(width: 64, height: 44)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(selected ? Color.accentColor : .primary.opacity(0.22),
                                   style: StrokeStyle(lineWidth: selected ? 2 : 1,
                                                      dash: paper == .photo && !selected ? [4, 3] : []))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(paper.title)
        .contextMenu {
            if paper == .photo, backgroundImage != nil {
                Button("更换背景图片", systemImage: "photo") { showsBackgroundPicker = true }
                Button("删除背景图片", systemImage: "trash", role: .destructive) { confirmsBackgroundDeletion = true }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func selectReaderTheme(_ preset: ReaderStylePreset, resetsPaper: Bool = true) {
        if preset.isDark { night.lastDark = preset.id } else { night.lastLight = preset.id }
        if night.mode != .manual {
            night.mode = .manual
            Toast.show("已切换为手动", kind: .information)
            DiagnosticLog.shared.record(.info, category: "reader", message: "已切换为手动")
        }
        theme = preset.id
        themeMode = preset.isDark ? "2" : "1"
        if resetsPaper { readerPaper = .none }
    }

    private func setFollowsSystemBrightness(_ enabled: Bool) {
        followsSystemBrightness = enabled
        if enabled {
            storedReaderBrightness = 0
            UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
            readerBrightness = brightnessBeforeReading
        } else {
            brightnessBeforeReading = Double(UIScreen.main.brightness)
            readerBrightnessBinding.wrappedValue = max(brightnessBeforeReading, 0.05)
        }
    }

    var activePaperTile: UIImage? {
        themeMode == "3" ? nil : ReaderPaperTiles.image(for: readerPaper, theme: resolvedStyle)
    }

    var activeBackgroundImage: UIImage? {
        themeMode != "3" && readerPaper == .photo ? backgroundImage?.image : nil
    }

    var readerTextColor: UIColor {
        activeBackgroundImage == nil ? resolvedStyle.foreground : backgroundImage?.foreground ?? resolvedStyle.foreground
    }

    var backgroundColor: Color { Color(uiColor: resolvedStyle.background) }
    var foregroundColor: Color { Color(uiColor: readerTextColor) }
    var readerChromeTint: Color { Color(uiColor: resolvedStyle.foreground) }

    var readerChromeBackground: Color {
        Color(uiColor: resolvedStyle.id == ReaderStylePreset.night.id ? UIColor(hex: 0x161616) : resolvedStyle.background)
    }
}

@MainActor
private enum ReaderQuickPanelMeasurement {
    // Sum of the seven row heights, their six gaps, and the edge insets.
    static var contentHeight: CGFloat = 404
}

private struct ReaderQuickPanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ReaderQuickSettingsShell<Content: View>: View {
    let background: Color
    let dismiss: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var showsControls = false
    @State private var contentHeight = ReaderQuickPanelMeasurement.contentHeight

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)
                ReaderChromePanel(background: background) {
                    if showsControls {
                        ScrollView {
                            content().background {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: ReaderQuickPanelHeightKey.self, value: proxy.size.height)
                                }
                            }
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: min(contentHeight, geometry.size.height * 0.72), alignment: .top)
                .onPreferenceChange(ReaderQuickPanelHeightKey.self) { measured in
                    guard measured > 0 else { return }
                    Task { @MainActor in
                        ReaderQuickPanelMeasurement.contentHeight = measured
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { contentHeight = measured }
                    }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { value in
                    if value.translation.height > 50,
                       value.translation.height > abs(value.translation.width) { dismiss() }
                })
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task {
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    guard !Task.isCancelled else { return }
                    showsControls = true
                }
            }
        }
    }
}

private struct ReaderPaperThumbnail: View {
    let paper: ReaderPaper
    let theme: ReaderStylePreset
    @State private var image: UIImage?

    var body: some View {
        Color(uiColor: theme.background)
            .overlay {
                if let image { Image(uiImage: image).resizable(resizingMode: .tile) }
            }
            .task {
                // Give the settings transition its first frame before decoding thumbnails.
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { return }
                image = ReaderPaperTiles.image(for: paper, theme: theme)
            }
    }
}

private struct ReaderTrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}

private struct ReaderBrightnessTrack: View {
    @Binding var value: Double

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - 28, 1)
            ReaderCapsuleTrack(fraction: (value - 0.05) / 0.95)
                .overlay { Color.clear.contentShape(Rectangle()) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                value = 0.05 + min(max((gesture.location.x - 14) / travel, 0), 1) * 0.95
            })
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("阅读亮度")
        .accessibilityValue("\(Int(value * 100))%")
        .accessibilityIdentifier("reader.brightness")
        .accessibilityAdjustableAction { direction in
            value = min(max(value + (direction == .increment ? 0.05 : -0.05), 0.05), 1)
        }
    }
}

struct ReaderFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
