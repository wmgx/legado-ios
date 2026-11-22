import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 进度保存与朗读控制
extension ReaderView {
    func saveProgress(immediate: Bool = false) {
        guard !isStylePreview else { return }
        guard let chapter = model.currentChapter else { return }
        let autoScrolling = isAutoReading && usesContinuousReader && !pausesAutoReading
        let anchor = autoScrolling ? inputActions.completeScrollAnchor?() : nil
        let visiblePosition = anchor?.chapter == model.currentIndex ? anchor?.position ?? readerPosition : readerPosition
        let position = followsSpeechPosition && speechChapterIndex == model.currentIndex && !speech.isBetweenSegments && (speech.isSpeaking || speech.isPaused)
            ? speech.currentCharacterPosition : visiblePosition
        let markRead = !model.content.isEmpty && model.hasLoadedCurrentChapter && chapterFailure == nil
        if markRead, !visitedChapters.contains(chapter.title) { visitedChapters.insert(chapter.title) }
        let currentBook = book
        model.progressSaveGeneration &+= 1
        model.progressSaveTask?.cancel()
        model.progressSaveTask = Task { @MainActor [weak library] in
            if !immediate { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard !Task.isCancelled, let library else { return }
            await library.updateProgress(for: currentBook, chapter: chapter, position: position,
                                         markRead: markRead, autoScrolling: autoScrolling)
        }
    }

    func stopSpeechIfNeeded(endingSession: Bool = true) {
        if endingSession { resetSpeechSessionUI() }
        else { speechStartGeneration &+= 1 }
        speech.stop(clearsError: endingSession)
    }

    func resetSpeechSessionUI() {
        speechStartGeneration &+= 1
        readerJumpPosition = nil
        speechFollowPosition = nil
        showsParagraphPlayback = false
        followsSpeechPosition = false
        speechChapterIndex = nil
        speechChapterText = ""
        speechPageRanges = []
        resumesSpeechAfterChapterLoad = false
        setSpeechTimer(nil)
        showsSpeechTimer = false
        showsSpeechRate = false
    }

    func restartSpeechAfterReaderLayoutChange(clearsPageRanges: Bool = true) {
        if clearsPageRanges { readerPageRanges = [] }
        guard speech.isSpeaking || speech.isPaused else { return }
        let paused = speech.isPaused
        let position = speech.currentCharacterPosition
        speechStartGeneration &+= 1
        speech.stop()
        configureSpeech()
        if speechChapterIndex == model.currentIndex {
            if followsSpeechPosition { readerPosition = position }
            startConfiguredSpeech(from: position, startsPaused: paused)
        } else if readAloudByPage, speechPageRanges.indices.contains(speechPageIndex) {
            speakPage(at: speechPageIndex, from: position, startsPaused: paused)
        } else {
            speakChapterText(from: position, startsPaused: paused)
        }
    }

    func toggleSpeech() {
        isAutoReading = false
        if speech.isSpeaking || speech.isPaused {
            stopSpeechIfNeeded()
            return
        }
        showsParagraphPlayback = true
        followsSpeechPosition = true
        speechFollowPosition = nil
        startConfiguredSpeech()
    }

    var speechTimerLabel: String {
        guard let speechTimer else { return "定时" }
        if speechTimer.stopsAfterChapter || speechTimer.chaptersLeft == 1 { return "本章后" }
        if let chapters = speechTimer.chaptersLeft { return "剩\(chapters)章" }
        let seconds = speechTimer.secondsLeft
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    var sleepTimerButton: some View {
        Button {
            showsCustomSpeechTimer = false
            showsSpeechTimer = true
        } label: {
            let active = speechTimer != nil
            VStack(spacing: 2) {
                Image(systemName: "timer")
                    .font(.system(size: 19, weight: active ? .semibold : .regular))
                Text(speechTimerLabel)
                    .font(.system(size: 11, weight: active ? .semibold : .regular).monospacedDigit())
            }
            .foregroundStyle(active ? .primary : .secondary)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 52, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("定时关闭")
        .accessibilityValue(speechTimer == nil ? "未开启" : speechTimerLabel)
        .accessibilityIdentifier("reader.sleepTimer")
    }

    var speechPanelIsDark: Bool { resolvedStyle.id == "night" || appColorScheme == .dark }

    var speechTimerOverlay: some View {
        ReaderBottomPanel(isPresented: $showsSpeechTimer, isDark: speechPanelIsDark,
                          maxWidth: horizontalSizeClass == .regular ? 520 : .infinity,
                          dragExclusion: showsCustomSpeechTimer ? 56..<236 : nil) {
            VStack(spacing: 0) {
                if showsCustomSpeechTimer {
                    speechTimerCustomPanel.transition(.opacity)
                } else {
                    speechTimerMainPanel.transition(.opacity)
                }
            }
            .animation(readerBottomPanelAnimation, value: showsCustomSpeechTimer)
        }
    }

    var effectiveSpeechRate: Int { ttsFollowSystem ? 5 : ttsSpeechRate }

    func speechRateText(_ rate: Int) -> String {
        String(format: "%.1f", Double(rate + 5) / 10)
    }

    var speechRateButton: some View {
        Button { showsSpeechRate = true } label: {
            VStack(spacing: 2) {
                Text("\(speechRateText(effectiveSpeechRate))×")
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Text("倍速").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 52, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("朗读倍速")
        .accessibilityValue("\(speechRateText(effectiveSpeechRate)) 倍")
        .accessibilityIdentifier("reader.speechRate")
    }

    var speechRateOverlay: some View {
        ReaderBottomPanel(isPresented: $showsSpeechRate, isDark: speechPanelIsDark,
                          maxWidth: horizontalSizeClass == .regular ? 520 : .infinity) {
            VStack(spacing: 0) {
                speechPanelTitleBar("朗读倍速", close: { showsSpeechRate = false })
                VStack(spacing: 0) {
                    HStack {
                        Text("当前 \(speechRateText(effectiveSpeechRate))×").monospacedDigit()
                        Spacer()
                        Text("所有书籍")
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(height: 36)
                    VStack(spacing: 10) {
                        speechRateChips([3, 5, 7])
                        speechRateChips([10, 13, 15])
                    }
                    HStack {
                        speechRateAdjustment("minus", label: "降低朗读倍速", amount: -1)
                            .disabled(effectiveSpeechRate <= 0)
                        Slider(value: Binding(get: { Double(min(effectiveSpeechRate, 25) + 5) / 10 },
                                              set: { selectSpeechRate(Int(($0 * 10).rounded()) - 5) }),
                               in: 0.5...3, step: 0.1)
                            .accessibilityLabel("细调朗读倍速")
                        speechRateAdjustment("plus", label: "提高朗读倍速", amount: 1)
                            .disabled(effectiveSpeechRate >= 45)
                    }
                    .padding(.top, 16)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
            }
        }
    }

    func speechRateChips(_ rates: [Int]) -> some View {
        HStack(spacing: 10) {
            ForEach(rates, id: \.self) { rate in
                speechPanelChip("\(speechRateText(rate))×", selected: effectiveSpeechRate == rate) {
                    selectSpeechRate(rate)
                }
            }
        }
    }

    func speechRateAdjustment(_ image: String, label: String, amount: Int) -> some View {
        Button { selectSpeechRate(effectiveSpeechRate + amount) } label: {
            Image(systemName: image)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    func selectSpeechRate(_ rate: Int) {
        ttsSpeechRate = rate
        ttsFollowSystem = false
    }

    func speechPanelTitleBar(_ title: String, close: @escaping () -> Void) -> some View {
        speechPanelTitleBar(title, icon: "chevron.down", label: "关闭面板", close: close) {
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
    }

    func speechPanelTitleBar<Trailing: View>(_ title: String, icon: String, label: String, close: @escaping () -> Void,
                                              @ViewBuilder trailing: () -> Trailing) -> some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: close) {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(label)
                Spacer()
                trailing()
            }
            .padding(.horizontal, 8)
            .buttonStyle(.plain)
        }
        .frame(height: 56)
    }

    var customSpeechTimerTitleBar: some View {
        speechPanelTitleBar("自定义时长", icon: "chevron.left", label: "返回", close: { showsCustomSpeechTimer = false }) {
            Button("确定") {
                lastCustomSpeechTimerMinutes = customSpeechTimerMinutes
                selectSpeechTimer(.customMinutes(customSpeechTimerMinutes))
            }
            .font(.system(size: 17, weight: .semibold))
            .frame(minHeight: 44)
            .padding(.trailing, 8)
        }
    }

    var speechTimerStatus: String {
        if speechTimer?.stopsAfterChapter == true || speechTimer?.chaptersLeft == 1 {
            return "本章结束后停止"
        }
        if let chapters = speechTimer?.chaptersLeft { return "再播 \(chapters) 章后停止" }
        return speechTimerFinishChapter ? "\(speechTimerLabel) 后读完当前章停止" : "将在 \(speechTimerLabel) 后停止"
    }

    var speechTimerMainPanel: some View {
        let selectedCustomMinutes: Int? = {
            if case .customMinutes(let minutes) = speechTimer?.selection { return minutes }
            return nil
        }()
        return VStack(spacing: 0) {
            speechPanelTitleBar("定时关闭", close: { showsSpeechTimer = false })
            VStack(alignment: .leading, spacing: 0) {
                if speechTimer != nil {
                    HStack {
                        Text(speechTimerStatus).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        Button("关闭定时") { selectSpeechTimer(nil) }
                            .foregroundStyle(Color.red)
                            .buttonStyle(.plain)
                    }
                    .font(.system(size: 14))
                    .frame(height: 36)
                }
                Text("按章节")
                    .font(.system(size: 17, weight: .semibold))
                    .padding(.top, 8)
                HStack(spacing: 12) {
                    speechTimerOption("播完本章", selection: .chapters(1))
                    speechTimerOption("播完3章", selection: .chapters(3))
                    speechTimerOption("播完5章", selection: .chapters(5))
                }
                .padding(.top, 12)
                HStack {
                    Text("按时间").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Button {
                        speechTimerFinishChapter.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: speechTimerFinishChapter ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(speechTimerFinishChapter ? .primary : .secondary)
                            Text("播完整章").font(.system(size: 15))
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播完整章")
                    .accessibilityAddTraits(speechTimerFinishChapter ? .isSelected : [])
                }
                .padding(.top, 28)
                HStack(spacing: 10) {
                    ForEach([10, 30, 60, 90], id: \.self) { minutes in
                        speechTimerOption("\(minutes)分钟", selection: .minutes(minutes))
                    }
                }
                .padding(.top, 12)
                Button {
                    customSpeechTimerMinutes = lastCustomSpeechTimerMinutes
                    showsCustomSpeechTimer = true
                } label: {
                    HStack(spacing: 4) {
                        Text(selectedCustomMinutes.map { "自定义时长 · \($0)分钟" } ?? "自定义时长")
                            .font(.system(size: 16, weight: selectedCustomMinutes == nil ? .regular : .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
            }
            .padding(.horizontal, 20)
        }
    }

    var speechTimerCustomPanel: some View {
        VStack(spacing: 0) {
            customSpeechTimerTitleBar
            Picker("自定义时长", selection: $customSpeechTimerMinutes) {
                ForEach(Array(stride(from: 5, through: 180, by: 5)), id: \.self) { minutes in
                    Text("\(minutes) 分钟").tag(minutes)
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 180)
            .clipped()
            Text(speechTimerFinishChapter ? "时间到后读完当前章再停止" : "时间到后停止朗读")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    func speechTimerOption(_ title: String, selection: ReaderSpeechTimer.Selection) -> some View {
        speechPanelChip(title, selected: speechTimer?.selection == selection) { selectSpeechTimer(selection) }
    }

    func speechPanelChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(.system(size: 16, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46)
                .background(Color(uiColor: speechPanelIsDark ? .tertiarySystemBackground : .secondarySystemBackground),
                            in: Capsule())
                .overlay {
                    if selected { Capsule().strokeBorder(Color.primary, lineWidth: 1.5) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var speechParagraphRange: NSRange? {
        guard speechChapterIndex == model.currentIndex, speech.currentRange != nil, speech.isSpeaking || speech.isPaused, !model.content.isEmpty else { return nil }
        let source = model.content as NSString
        let position = min(max(speech.currentCharacterPosition, 0), source.length - 1)
        return speech.progress.highlight(paragraph: source.paragraphRange(for: NSRange(location: position, length: 0)), position: position)
    }

    var paragraphSpeechAction: ((Int, Int) -> Void)? {
        guard showsParagraphPlayback else { return nil }
        return { chapter, position in
            if chapter == model.currentIndex, speechParagraphRange?.location == position {
                handleTapAction(13)
            } else {
                startParagraphSpeech(chapter: chapter, position: position)
            }
        }
    }

    func detachSpeechPosition() {
        guard speech.isSpeaking || speech.isPaused else { return }
        followsSpeechPosition = false
        readerJumpPosition = nil
    }

    func returnToSpeechPosition() {
        guard let chapter = speechChapterIndex else { return }
        let position = speech.currentCharacterPosition
        if chapter != model.currentIndex {
            saveProgress(immediate: true)
            pendingChapter = nil
            model.select(index: chapter, position: position)
        } else {
            let generation = model.chapterLoadGeneration
            readerJumpPosition = nil
            DispatchQueue.main.async {
                guard followsSpeechPosition, model.chapterLoadGeneration == generation,
                      speechChapterIndex == model.currentIndex else { return }
                readerJumpPosition = speech.currentCharacterPosition
            }
        }
        readerPosition = position
        followsSpeechPosition = true
        showsReaderMenu = false
    }

    func speakFromCurrentPage() {
        let position = usesContinuousReader ? readerPosition : readerPageRanges.first {
            readerPosition < NSMaxRange($0)
        }?.location ?? readerPosition
        startParagraphSpeech(chapter: model.currentIndex, position: position)
    }

    func startParagraphSpeech(chapter: Int, position: Int) {
        speechStartGeneration &+= 1
        speech.stop(preservingNowPlaying: true)
        speechFollowPosition = nil
        followsSpeechPosition = true
        showsParagraphPlayback = true
        showsReaderMenu = false
        isAutoReading = false
        let generation = speechStartGeneration
        Task {
            await loadHTTPEngines()
            guard generation == speechStartGeneration else { return }
            if chapter != model.currentIndex {
                saveProgress(immediate: true)
                resumesSpeechAfterChapterLoad = true
                readerJumpPosition = nil
                readerPageRanges = []
                model.select(index: chapter, position: position)
                configureSpeech()
            } else {
                readerPosition = position
                configureSpeech()
                startConfiguredSpeech()
            }
        }
    }

    func startConfiguredSpeech(from position: Int? = nil, startsPaused: Bool = false) {
        if readAloudByPage {
            guard !readerPageRanges.isEmpty else {
                guard !model.content.isEmpty else { return }
                let generation = speechStartGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard generation == speechStartGeneration,
                          readAloudByPage,
                          speech.isBetweenSegments || (!speech.isSpeaking && !speech.isPaused) else { return }
                    startConfiguredSpeech(from: position, startsPaused: speech.isBetweenSegments ? speech.isPaused : startsPaused)
                }
                return
            }
            speechChapterIndex = model.currentIndex
            speechChapterText = model.content
            speechPageRanges = readerPageRanges
            configureSpeech()
            let position = position ?? readerPosition
            let pageIndex = readerPageRanges.firstIndex { position < NSMaxRange($0) }
                ?? max(readerPageRanges.count - 1, 0)
            speechPageIndex = pageIndex
            speakPage(at: pageIndex, from: position, startsPaused: startsPaused)
            return
        }
        speechChapterIndex = model.currentIndex
        speechChapterText = model.content
        speechPageRanges = []
        configureSpeech()
        speakChapterText(from: position ?? readerPosition, startsPaused: startsPaused)
    }

    func speakChapterText(from position: Int, startsPaused: Bool = false) {
        let content = speechChapterText as NSString
        guard content.length > 0 else { return }
        let proposed = min(max(position, 0), content.length - 1)
        let start = content.rangeOfComposedCharacterSequence(at: proposed).location
        guard speech.progress.hasSpeech(from: start, to: content.length) else { continueSpeechToNextChapter(); return }
        let text = content.substring(from: start)
        if let engine = selectedHTTPEngine {
            speech.speakHTTP(
                engine: engine,
                text: text,
                continuesAcrossChapters: true,
                characterOffset: start, startsPaused: startsPaused, nextChapter: { prefetchNextChapterSpeech(engine: engine) }
            )
        } else {
            speech.speak(text, continuesAcrossChapters: true, characterOffset: start, startsPaused: startsPaused)
        }
    }

    func speakPage(at index: Int, from position: Int? = nil, startsPaused: Bool = false) {
        guard speechPageRanges.indices.contains(index) else {
            continueSpeechToNextChapter()
            return
        }
        let range = speechPageRanges[index]
        let start = min(max(position ?? range.location, range.location), NSMaxRange(range))
        let pageRange = NSRange(location: start, length: max(NSMaxRange(range) - start, 0))
        guard pageRange.length > 0, speech.progress.hasSpeech(from: start, to: NSMaxRange(pageRange)) else {
            continueSpeechToNextPage(startsPaused: startsPaused)
            return
        }
        let pageText = (speechChapterText as NSString).substring(with: pageRange)
        if let engine = selectedHTTPEngine {
            speech.speakHTTP(
                engine: engine,
                text: pageText,
                continuesAcrossChapters: true,
                characterOffset: start, startsPaused: startsPaused, followingPages: upcomingSpeechPages(after: index),
                nextChapter: { prefetchNextChapterSpeech(engine: engine) }
            )
        } else {
            speech.speak(pageText, continuesAcrossChapters: true, characterOffset: start, startsPaused: startsPaused)
        }
    }

    func continueSpeechToNextPage(startsPaused: Bool = false) {
        guard readAloudByPage, speechPageRanges.indices.contains(speechPageIndex) else {
            continueSpeechToNextChapter()
            return
        }
        // 用户手动翻走（不再跟随朗读）时，只推进朗读，不把画面拉回朗读页。
        let position = NSMaxRange(speechPageRanges[speechPageIndex])
        if speechChapterIndex == model.currentIndex, !readerPageRanges.isEmpty {
            speechPageRanges = readerPageRanges
        }
        guard let nextPage = speechPageRanges.firstIndex(where: {
            position < NSMaxRange($0) && speech.progress.hasSpeech(from: max(position, $0.location), to: NSMaxRange($0))
        }) else {
            continueSpeechToNextChapter()
            return
        }
        speechPageIndex = nextPage
        let nextPosition = max(position, speechPageRanges[nextPage].location)
        if followsSpeechPosition {
            readerPosition = nextPosition
            readerJumpPosition = nil
            speechFollowPosition = nextPosition
        }
        speakPage(at: speechPageIndex, from: nextPosition, startsPaused: startsPaused)
    }

    func continueSpeechToNextChapter() {
        pendingChapter = nil
        let timerFinished = speechTimer?.chapterFinished(now: Date(), finishChapter: speechTimerFinishChapter) == true
        if !timerFinished, let chapter = speechChapterIndex, chapter != model.currentIndex || !followsSpeechPosition {
            let generation = speechStartGeneration
            Task {
                guard let next = model.nextReadableIndex(after: chapter) else {
                    if generation == speechStartGeneration { stopSpeechIfNeeded() }
                    return
                }
                let text = await model.nextSpeechContent(after: chapter, rules: replaceRules.rules)
                guard generation == speechStartGeneration else { return }
                if followsSpeechPosition || text == nil {
                    if text == nil { followsSpeechPosition = true }
                    resumesSpeechAfterChapterLoad = true
                    readerJumpPosition = nil
                    readerPageRanges = []
                    model.select(index: next)
                    return
                }
                guard let text else { return }
                speechChapterIndex = next
                speechChapterText = text
                speechPageRanges = []
                configureSpeech()
                speakChapterText(from: 0)
            }
            return
        }
        guard !timerFinished, model.canGoNext else {
            stopSpeechIfNeeded()
            return
        }
        saveProgress(immediate: true)
        resumesSpeechAfterChapterLoad = true
        readerJumpPosition = nil
        readerPageRanges = []
        model.goNext()
        configureSpeech()
        previousSpreads[model.currentIndex] = nil
        spreadStarts[model.currentIndex] = 0
        readerPosition = model.requestedPosition
    }

    func moveSpeechToChapter(direction: Int) {
        pendingChapter = nil
        let canMove = direction < 0 ? model.canGoPrevious : model.canGoNext
        guard canMove else { return }
        saveProgress(immediate: true)
        speech.stop(preservingNowPlaying: true)
        resumesSpeechAfterChapterLoad = true
        readerJumpPosition = nil
        readerPageRanges = []
        if direction < 0 { model.goPrevious() } else { model.goNext() }
        configureSpeech()
        previousSpreads[model.currentIndex] = nil
        spreadStarts[model.currentIndex] = 0
        readerPosition = model.requestedPosition
    }

    func selectSpeechTimer(_ selection: ReaderSpeechTimer.Selection?) {
        setSpeechTimer(selection)
        showsSpeechTimer = false
    }

    func setSpeechTimer(_ selection: ReaderSpeechTimer.Selection?) {
        speechTimerTask?.cancel()
        speechTimerTask = nil
        speechTimer = selection.map { ReaderSpeechTimer($0, now: Date(), running: !speech.isPaused && chapterScrub == nil) }
        guard let speechTimer, speechTimer.chaptersLeft == nil else { return }
        speechTimerTask = Task { @MainActor in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    updateSpeechTimer()
                }
            } catch { }
        }
    }

    func updateSpeechTimer() {
        guard var timer = speechTimer else { return }
        if timer.update(now: Date(), running: !speech.isPaused && chapterScrub == nil,
                        finishChapter: speechTimerFinishChapter) {
            stopSpeechIfNeeded()
        } else if timer != speechTimer {
            speechTimer = timer
        }
    }

    func configureSpeech() {
        let title = speechChapterIndex.flatMap { $0 != model.currentIndex && model.chapters.indices.contains($0) ? model.displayed(model.chapters[$0].title) : nil } ?? model.title
        speech.progress.prepare(speechChapterText, title: title)
        speech.onlineVoice = selectedHTTPEngine.map { bookOnlineVoice ?? savedSpeechVoice($0) } ?? ""
        speech.configure(
            followsSystemRate: ttsFollowSystem,
            speechRate: ttsSpeechRate,
            readByPage: readAloudByPage,
            streamsHTTPAudio: streamReadAloudAudio,
            voiceIdentifier: model.book.readConfig?.ttsEngine == "" ? model.book.readConfig?.ttsVoice ?? systemTTSVoice : systemTTSVoice,
            ignoresAudioFocus: ignoreAudioFocus,
            pausesForPhoneCalls: pauseReadAloudWhilePhoneCalls,
            bookName: model.book.name,
            chapterTitle: title,
            author: model.book.author,
            coverURL: model.book.customCoverUrl ?? model.book.coverUrl,
            isPrivateBook: library.isPrivateBook(model.book)
        )
    }

    static func globalPageAnimation() -> Int {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "pageAnim") == nil,
           let legacy = defaults.object(forKey: "readerPageAnimation") as? NSNumber {
            defaults.set(legacy.intValue, forKey: "pageAnim")
        }
        return defaults.integer(forKey: "pageAnim")
    }

    var bookOnlineVoice: String? { model.book.readConfig?.ttsEngine == nil ? nil : model.book.readConfig?.ttsVoice }

    var selectedHTTPEngine: HttpTTS? {
        let value = model.book.readConfig?.ttsEngine ?? appTTSEngine
        guard let id = Int64(value) else { return nil }
        return httpTTSEngines.first { $0.id == id }?
            .usingVoice(bookOnlineVoice)
    }

    var speechSettings: some View {
        let content = model.content as NSString
        let proposed = min(max(readerPosition, 0), max(content.length - 1, 0))
        let start = content.length > 0 ? content.rangeOfComposedCharacterSequence(at: proposed).location : 0
        return SpeechSettingsView(bookName: book.name, bookVoice: bookTTSVoiceBinding,
                                  sampleText: String(content.substring(from: start).prefix(160)),
                                  chapterPreviewText: String(model.content.prefix(30)), readerBack: {
                                      showsSpeechSettings = false
                                  }, onDefaultVoiceChanged: {
                                      let voice = model.book.readConfig
                                      if voice?.ttsVoice == nil, voice?.ttsEngine == nil || voice?.ttsEngine == appTTSEngine {
                                          restartSpeechAfterReaderLayoutChange()
                                      }
                                  })
            .onDisappear { Task { await loadHTTPEngines() } }
    }

    var bookTTSVoiceBinding: Binding<BookSpeechVoice> {
        Binding(
            get: { BookSpeechVoice(engine: model.book.readConfig?.ttsEngine, voice: model.book.readConfig?.ttsVoice) },
            set: { value in
                guard value.engine != model.book.readConfig?.ttsEngine
                        || value.voice != model.book.readConfig?.ttsVoice else { return }
                let updated = model.setTTSVoice(engine: value.engine, voice: value.voice)
                restartSpeechAfterReaderLayoutChange()
                Task { await library.addOrUpdate(updated) }
            }
        )
    }

    func loadHTTPEngines() async {
        guard let database = try? LegadoDatabase(url: LegadoDatabase.defaultURL()) else { return }
        let repository = SQLiteConfigurationRepository(database: database)
        var values = (try? await repository.loadHttpTTS()) ?? []
        if values.isEmpty,
           let url = Bundle.main.url(forResource: "httpTTS", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let defaults = try? JSONDecoder().decode([HttpTTS].self, from: data) {
            values = defaults
            try? await repository.saveHttpTTS(values)
        }
        httpTTSEngines = values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !appTTSEngine.isEmpty, !values.contains(where: { String($0.id) == appTTSEngine }) { appTTSEngine = "" }
    }
}


private let readerBottomPanelAnimation = Animation.spring(response: 0.3, dampingFraction: 0.9)

private struct ReaderBottomPanel<Content: View>: View {
    @Binding var isPresented: Bool
    let isDark: Bool
    let maxWidth: CGFloat
    var dragExclusion: Range<CGFloat>? = nil
    @ViewBuilder let content: () -> Content
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            if isPresented {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { isPresented = false }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                content()
                    .padding(.bottom, 16)
                    .frame(maxWidth: maxWidth)
                    .background {
                        RoundedRectangle(cornerRadius: 20)
                            .fill(Color(uiColor: isDark ? .secondarySystemBackground : .systemBackground))
                            .padding(.bottom, -20)
                            .ignoresSafeArea(edges: .bottom)
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(coordinateSpace: .named("readerBottomPanel"))
                        .updating($drag) { value, drag, _ in
                            guard acceptsDrag(value) else { return }
                            drag = max(0, value.translation.height)
                        }
                        .onEnded { value in
                            if acceptsDrag(value), value.translation.height > 80 { isPresented = false }
                        })
                    .coordinateSpace(name: "readerBottomPanel")
                    .offset(y: drag)
                    .animation(drag == 0 ? readerBottomPanelAnimation : nil, value: drag)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { isPresented = false }
                    .transition(.move(edge: .bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(.container, edges: .horizontal)
        .animation(readerBottomPanelAnimation, value: isPresented)
        .allowsHitTesting(isPresented)
    }

    private func acceptsDrag(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.height) > abs(value.translation.width)
            && dragExclusion?.contains(value.startLocation.y) != true
    }
}
