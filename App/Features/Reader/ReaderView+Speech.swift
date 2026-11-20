import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 进度保存与朗读控制
extension ReaderView {
    func saveProgress(immediate: Bool = false) {
        guard !isStylePreview else { return }
        guard let chapter = model.currentChapter else { return }
        let position = (speech.isSpeaking || speech.isPaused) ? speech.currentCharacterPosition : readerPosition
        let markRead = !model.content.isEmpty && model.hasLoadedCurrentChapter
        if markRead { visitedChapters.insert(chapter.title) }
        let currentBook = book
        progressSaveGeneration &+= 1
        progressSaveTask?.cancel()
        progressSaveTask = Task { @MainActor [weak library] in
            if !immediate { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard !Task.isCancelled, let library else { return }
            await library.updateProgress(for: currentBook, chapter: chapter, position: position,
                                         markRead: markRead)
        }
    }

    func stopSpeechIfNeeded(endingSession: Bool = true) {
        if endingSession { resetSpeechSessionUI() }
        else { speechStartGeneration &+= 1 }
        speech.stop(clearsError: endingSession)
    }

    func resetSpeechSessionUI() {
        speechStartGeneration &+= 1
        showsParagraphPlayback = false
        followsSpeechPosition = false
        resumesSpeechAfterChapterLoad = false
        setSpeechTimer(nil)
        showsSpeechTimer = false
    }

    func restartSpeechAfterReaderLayoutChange() {
        readerPageRanges = []
        guard speech.isSpeaking || speech.isPaused else { return }
        let paused = speech.isPaused
        readerPosition = min(speech.currentCharacterPosition, model.content.utf16.count)
        speechStartGeneration &+= 1
        speech.stop()
        configureSpeech()
        startConfiguredSpeech(startsPaused: paused)
    }

    func toggleSpeech() {
        isAutoReading = false
        configureSpeech()
        if speech.isSpeaking || speech.isPaused {
            stopSpeechIfNeeded()
            return
        }
        showsParagraphPlayback = true
        followsSpeechPosition = true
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
            speechTimerDrag = 0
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
            .frame(minWidth: 52, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("定时关闭")
        .accessibilityValue(speechTimer == nil ? "未开启" : speechTimerLabel)
        .accessibilityIdentifier("reader.sleepTimer")
    }

    var speechTimerAnimation: Animation { .spring(response: 0.3, dampingFraction: 0.9) }

    var speechTimerIsDark: Bool { resolvedStyle.id == "night" || appColorScheme == .dark }

    var speechTimerOverlay: some View {
        ZStack(alignment: .bottom) {
            if showsSpeechTimer {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { showsSpeechTimer = false }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                VStack(spacing: 0) {
                    if showsCustomSpeechTimer {
                        speechTimerCustomPanel.transition(.opacity)
                    } else {
                        speechTimerMainPanel.transition(.opacity)
                    }
                }
                .padding(.bottom, 16)
                .frame(maxWidth: horizontalSizeClass == .regular ? 520 : .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 20)
                        .fill(Color(uiColor: speechTimerIsDark ? .secondarySystemBackground : .systemBackground))
                        .padding(.bottom, -20)
                        .ignoresSafeArea(edges: .bottom)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(coordinateSpace: .named("speechTimerPanel"))
                    .onChanged { value in
                        // The wheel owns vertical gestures in its 180-point viewport.
                        let startY = value.startLocation.y
                        guard !showsCustomSpeechTimer || startY < 56 || startY >= 236 else { return }
                        speechTimerDrag = max(0, value.translation.height)
                    }
                    .onEnded { _ in
                        withAnimation(speechTimerAnimation) {
                            if speechTimerDrag > 80 { showsSpeechTimer = false }
                            speechTimerDrag = 0
                        }
                    })
                .coordinateSpace(name: "speechTimerPanel")
                .offset(y: speechTimerDrag)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { showsSpeechTimer = false }
                .transition(.move(edge: .bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(.container, edges: .horizontal)
        .animation(speechTimerAnimation, value: showsSpeechTimer)
        .animation(speechTimerAnimation, value: showsCustomSpeechTimer)
    }

    func speechTimerTitleBar(custom: Bool) -> some View {
        ZStack {
            Text(custom ? "自定义时长" : "定时关闭")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button {
                    if custom { showsCustomSpeechTimer = false }
                    else { showsSpeechTimer = false }
                } label: {
                    Image(systemName: custom ? "chevron.left" : "chevron.down")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(custom ? "返回" : "关闭面板")
                Spacer()
                if custom {
                    Button("确定") {
                        lastCustomSpeechTimerMinutes = customSpeechTimerMinutes
                        selectSpeechTimer(.customMinutes(customSpeechTimerMinutes))
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .frame(minHeight: 44)
                    .padding(.trailing, 8)
                } else {
                    Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .buttonStyle(.plain)
        }
        .frame(height: 56)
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
            speechTimerTitleBar(custom: false)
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
            speechTimerTitleBar(custom: true)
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
        let selected = speechTimer?.selection == selection
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selectSpeechTimer(selection)
        } label: {
            Text(title)
                .font(.system(size: 16, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46)
                .background(Color(uiColor: speechTimerIsDark ? .tertiarySystemBackground : .secondarySystemBackground),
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
        guard speech.currentRange != nil, speech.isSpeaking || speech.isPaused, !model.content.isEmpty else { return nil }
        let source = model.content as NSString
        return source.paragraphRange(for: NSRange(location: min(max(speech.currentCharacterPosition, 0), source.length - 1), length: 0))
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

    func startParagraphSpeech(chapter: Int, position: Int) {
        stopSpeechIfNeeded(endingSession: false)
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
                model.select(index: chapter, position: position)
            } else {
                readerPosition = position
                configureSpeech()
                startConfiguredSpeech()
            }
        }
    }

    func startConfiguredSpeech(startsPaused: Bool = false) {
        if readAloudByPage {
            guard !readerPageRanges.isEmpty else {
                guard !model.content.isEmpty else { return }
                let generation = speechStartGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard generation == speechStartGeneration,
                          readAloudByPage,
                          !speech.isSpeaking,
                          !speech.isPaused else { return }
                    startConfiguredSpeech(startsPaused: startsPaused)
                }
                return
            }
            let pageIndex = readerPageRanges.firstIndex { readerPosition < NSMaxRange($0) }
                ?? max(readerPageRanges.count - 1, 0)
            speechPageIndex = pageIndex
            speakPage(at: pageIndex, from: readerPosition, startsPaused: startsPaused)
            return
        }
        let content = model.content as NSString
        guard content.length > 0 else { return }
        let proposed = min(max(readerPosition, 0), content.length - 1)
        let start = content.rangeOfComposedCharacterSequence(at: proposed).location
        let text = content.substring(from: start)
        if let engine = selectedHTTPEngine {
            speech.speakHTTP(
                engine: engine,
                text: text,
                continuesAcrossChapters: true,
                characterOffset: start, startsPaused: startsPaused
            )
            prefetchNextChapterSpeech(engine: engine)
        } else {
            speech.speak(text, continuesAcrossChapters: true, characterOffset: start, startsPaused: startsPaused)
        }
    }

    func speakPage(at index: Int, from position: Int? = nil, startsPaused: Bool = false) {
        guard readerPageRanges.indices.contains(index) else {
            continueSpeechToNextChapter()
            return
        }
        let range = readerPageRanges[index]
        let start = min(max(position ?? range.location, range.location), NSMaxRange(range))
        let pageRange = NSRange(location: start, length: max(NSMaxRange(range) - start, 0))
        guard pageRange.length > 0 else {
            continueSpeechToNextPage()
            return
        }
        let pageText = (model.content as NSString).substring(with: pageRange)
        if let engine = selectedHTTPEngine {
            speech.speakHTTP(
                engine: engine,
                text: pageText,
                continuesAcrossChapters: true,
                characterOffset: start, startsPaused: startsPaused
            )
        } else {
            speech.speak(pageText, continuesAcrossChapters: true, characterOffset: start, startsPaused: startsPaused)
        }
    }

    func continueSpeechToNextPage() {
        guard readAloudByPage, readerPageRanges.indices.contains(speechPageIndex) else {
            continueSpeechToNextChapter()
            return
        }
        // 用户手动翻走（不再跟随朗读）时，只推进朗读，不把画面拉回朗读页。
        if followsSpeechPosition { readerPosition = NSMaxRange(readerPageRanges[speechPageIndex]) }
        guard readerPageRanges.indices.contains(speechPageIndex + 1) else {
            continueSpeechToNextChapter()
            return
        }
        speechPageIndex += 1
        let nextPosition = readerPageRanges[speechPageIndex].location
        if followsSpeechPosition {
            readerPosition = nextPosition
            readerJumpPosition = nextPosition
        }
        speakPage(at: speechPageIndex)
    }

    func prefetchNextChapterSpeech(engine: HttpTTS) {
        let generation = speechStartGeneration
        let chapter = model.chapterLoadGeneration
        Task {
            guard let content = await model.nextSpeechContent(
                rules: model.usesReplaceRules ? replaceRules.rules : []
            ), selectedHTTPEngine?.id == engine.id, generation == speechStartGeneration,
               chapter == model.chapterLoadGeneration, speech.isSpeaking || speech.isPaused else { return }
            speech.prefetchHTTP(engine: engine, text: content)
        }
    }

    func continueSpeechToNextChapter() {
        pendingChapter = nil
        let timerFinished = speechTimer?.chapterFinished(now: Date(), finishChapter: speechTimerFinishChapter) == true
        guard !timerFinished, model.canGoNext else {
            stopSpeechIfNeeded()
            return
        }
        saveProgress(immediate: true)
        resumesSpeechAfterChapterLoad = true
        readerJumpPosition = nil
        model.goNext()
        previousSpreads[model.currentIndex] = nil
        spreadStarts[model.currentIndex] = 0
        readerPosition = model.requestedPosition
    }

    func moveSpeechToChapter(direction: Int) {
        pendingChapter = nil
        let canMove = direction < 0 ? model.canGoPrevious : model.canGoNext
        guard canMove else { return }
        speech.stop()
        saveProgress(immediate: true)
        resumesSpeechAfterChapterLoad = true
        readerJumpPosition = nil
        if direction < 0 { model.goPrevious() } else { model.goNext() }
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
        speech.configure(
            followsSystemRate: ttsFollowSystem,
            speechRate: ttsSpeechRate,
            readByPage: readAloudByPage,
            streamsHTTPAudio: streamReadAloudAudio,
            voiceIdentifier: systemTTSVoice,
            ignoresAudioFocus: ignoreAudioFocus,
            pausesForPhoneCalls: pauseReadAloudWhilePhoneCalls,
            mediaButtonPerNext: mediaButtonPerNext,
            bookName: model.book.name,
            chapterTitle: model.title,
            author: model.book.author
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

    var selectedHTTPEngine: HttpTTS? {
        let value = model.book.readConfig?.ttsEngine ?? appTTSEngine
        guard let id = Int64(value) else { return nil }
        return httpTTSEngines.first { $0.id == id }
    }

    var speechSettings: some View {
        let content = model.content as NSString
        let proposed = min(max(readerPosition, 0), max(content.length - 1, 0))
        let start = content.length > 0 ? content.rangeOfComposedCharacterSequence(at: proposed).location : 0
        return SpeechSettingsView(bookName: book.name, bookEngine: bookTTSEngineBinding,
                                  sampleText: String(content.substring(from: start).prefix(160)))
            .onAppear { if speech.isSpeaking { handleTapAction(13) } }
            .onDisappear { Task { await loadHTTPEngines() } }
    }

    var bookTTSEngineBinding: Binding<String> {
        Binding(
            get: { model.book.readConfig?.ttsEngine ?? "__global__" },
            set: { value in
                let updated = model.setTTSEngine(value == "__global__" ? nil : value)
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
