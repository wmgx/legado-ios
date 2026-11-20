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
        speechTimerTask?.cancel()
        speechTimerTask = nil
        speechTimerRemaining = 0
        sleepTimerMinutes = 0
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
        scheduleSpeechTimer()
        startConfiguredSpeech()
    }

    var sleepTimerMenu: some View {
        Menu {
            Picker("定时停止", selection: $sleepTimerMinutes) {
                Text("不定时").tag(0)
                ForEach([15, 30, 45, 60, 90], id: \.self) { Text("\($0) 分钟后停止").tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: sleepTimerMinutes > 0 ? "moon.fill" : "moon")
                if speechTimerRemaining > 0 { Text("\(speechTimerRemaining) 分").monospacedDigit() }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("定时停止")
        .accessibilityValue(speechTimerRemaining > 0 ? "还剩 \(speechTimerRemaining) 分钟" : "未开启")
        .accessibilityIdentifier("reader.sleepTimer")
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
            scheduleSpeechTimer()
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
        guard model.canGoNext else {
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

    func scheduleSpeechTimer() {
        speechTimerTask?.cancel()
        speechTimerRemaining = sleepTimerMinutes
        guard speechTimerRemaining > 0 else { return }
        speechTimerTask = Task { @MainActor in
            do {
                while speechTimerRemaining > 0 {
                    try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                    if !speech.isSpeaking && !speech.isPaused && !resumesSpeechAfterChapterLoad && chapterScrub?.resumeSpeechPaused == nil {
                        speechTimerRemaining = 0
                        break
                    }
                    if !speech.isPaused, chapterScrub == nil { speechTimerRemaining -= 1 }
                    if speechTimerRemaining == 0 {
                        stopSpeechIfNeeded()
                    }
                }
            } catch { }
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
