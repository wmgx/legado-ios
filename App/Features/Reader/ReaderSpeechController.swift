@preconcurrency import AVFoundation
@preconcurrency import MediaPlayer
import SwiftUI

@MainActor
final class ReaderSpeechController: NSObject, ObservableObject, @preconcurrency AVSpeechSynthesizerDelegate, @preconcurrency AVAudioPlayerDelegate {
    @Published private(set) var isSpeaking = false
    @Published private(set) var isPaused = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var completionCount = 0
    @Published private(set) var currentCharacterPosition = 0
    @Published private(set) var currentRange: NSRange?
    @Published private(set) var isBuffering = false
    private static weak var audioSessionOwner: ReaderSpeechController?
    static private(set) weak var nowPlayingOwner: ReaderSpeechController?
    private let publishesNowPlaying: Bool
    private let synthesizer = AVSpeechSynthesizer()
    private let httpService: HttpTTSService
    private var playbackProgressTask: Task<Void, Never>?
    private var audioPlayer: AVAudioPlayer?
    private var streamPlayer: AVPlayer?
    private var streamLoader: IncrementalAudioResourceLoader?
    private var streamCompletionToken: NSObjectProtocol?
    private var streamFailureToken: NSObjectProtocol?
    private var streamStatus: NSKeyValueObservation?
    private var streamPlaybackStatus: NSKeyValueObservation?
    private var httpTask: Task<Void, Never>?
    private let buffer = ReaderSpeechBuffer()
    var progress = ReaderSpeechProgress()
    var onlineVoice = ""
    var onSeek: ((Int, Bool) -> Void)?
    private var followingPageSegments: [ReaderSpeechSegment] = []
    private var onApproachingChapterEnd: (() -> Void)?
    private var prefetchEngine: HttpTTS?
    private var prefetchRate = 0
    private var nextChapterSegments: [ReaderSpeechSegment] = []
    private var sessionID = UUID()
    private var httpSegments: [ReaderSpeechSegment] = []
    private var httpSegmentIndex = 0
    private var httpEngine: HttpTTS?
    private var systemSegments: [ReaderSpeechSegment] = []
    private var currentUtterance: AVSpeechUtterance?
    private var systemSegmentIndex = 0
    private var utteranceOffset = 0
    private var httpRateChangedWhilePaused = false
    private(set) var isBetweenSegments = false
    private var characterOffset = 0
    private var followsSystemRate = true
    private var speechRate = 5
    private var readByPage = false
    private var streamsHTTPAudio = true
    private var voiceIdentifier = ""
    private var continuesAcrossChapters = false
    private var notificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var resumesAfterInterruption = false
    private var ignoresAudioFocus = false
    private var pausesForPhoneCalls = false
    private var bookName = ""
    private var chapterTitle = ""
    private var author = ""
    private static let appArtwork = UIImage(named: "BrandIcon").map { nowPlayingArtwork($0) }
    private var isPrivateBook = false
    private var artwork: MPMediaItemArtwork?
    private var coverURL: String?
    private var artworkTask: Task<Void, Never>?
    var onNextChapter: (() -> Void)?
    var onPreviousChapter: (() -> Void)?
    var onRemoteStop: (() -> Void)?

    init(httpService: HttpTTSService = .init(), publishesNowPlaying: Bool = false) {
        self.httpService = httpService
        self.publishesNowPlaying = publishesNowPlaying
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
        observeAudioSession()
    }

    deinit {
        artworkTask?.cancel()
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        remoteCommandTargets.forEach { command, target in command.removeTarget(target) }
    }

    func toggle(text: String, continuesAcrossChapters: Bool = false) {
        if isSpeaking || isPaused {
            stop()
            return
        }
        speak(text, continuesAcrossChapters: continuesAcrossChapters)
    }

    func toggleHTTP(engine: HttpTTS, text: String, continuesAcrossChapters: Bool = false) {
        if isSpeaking || isPaused {
            stop()
            return
        }
        speakHTTP(engine: engine, text: text, continuesAcrossChapters: continuesAcrossChapters)
    }

    func reportChapterFailure(_ message: String) {
        errorMessage = message
    }

    func stop(preservingHTTPPrefetch: Bool = false, clearsError: Bool = false, preservingNowPlaying: Bool = false) {
        let keepsSession = preservingNowPlaying && Self.nowPlayingOwner === self
        sessionID = UUID()
        if clearsError { errorMessage = nil }
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .word)
        stopCurrentHTTPPlayback()
        if !preservingHTTPPrefetch {
            buffer.clear()
            nextChapterSegments = []
            prefetchEngine = nil
        }
        followingPageSegments = []
        onApproachingChapterEnd = nil
        if !keepsSession { progress.resetClock() }
        currentRange = nil
        httpSegments = []
        httpSegmentIndex = 0
        httpEngine = nil
        systemSegments = []
        systemSegmentIndex = 0
        characterOffset = 0
        continuesAcrossChapters = false
        httpRateChangedWhilePaused = false
        isBetweenSegments = keepsSession
        isSpeaking = keepsSession
        isPaused = false
        isBuffering = keepsSession
        if keepsSession {
            updateNowPlaying()
            return
        }
        if Self.nowPlayingOwner === self {
            removeRemoteCommands()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            Self.nowPlayingOwner = nil
        }
        if Self.audioSessionOwner === self {
            Self.audioSessionOwner = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func configure(
        followsSystemRate: Bool,
        speechRate: Int,
        readByPage: Bool,
        streamsHTTPAudio: Bool = true,
        voiceIdentifier: String = "",
        ignoresAudioFocus: Bool = false,
        pausesForPhoneCalls: Bool = false,
        bookName: String = "",
        chapterTitle: String = "",
        author: String = "",
        coverURL: String? = nil,
        isPrivateBook: Bool = false
    ) {
        self.followsSystemRate = followsSystemRate
        self.speechRate = min(max(speechRate, 0), 45)
        self.readByPage = readByPage
        self.streamsHTTPAudio = streamsHTTPAudio
        self.voiceIdentifier = voiceIdentifier
        self.ignoresAudioFocus = ignoresAudioFocus
        self.pausesForPhoneCalls = pausesForPhoneCalls
        self.isPrivateBook = isPrivateBook
        self.bookName = isPrivateBook ? Book.privateDisplayName : bookName
        self.chapterTitle = isPrivateBook ? Book.privateDisplayName : chapterTitle
        self.author = isPrivateBook ? "" : author
        loadArtwork(from: isPrivateBook ? nil : coverURL)
        updateNowPlaying()
    }

    func updateRate(_ rate: Int) {
        let oldRate = followsSystemRate ? 5 : speechRate
        speechRate = rate
        followsSystemRate = false
        guard rate != oldRate, !isBetweenSegments else { return }
        configureProgress()
        defer { updateNowPlaying() }
        if httpEngine != nil {
            buffer.clear()
            prefetchRate = rate + 5
            if isPaused {
                httpRateChangedWhilePaused = true
            } else if isSpeaking {
                playCurrentHTTPSegment(preservingPosition: true)
            }
        } else if currentUtterance != nil {
            currentUtterance = nil
            synthesizer.stopSpeaking(at: .immediate)
            if isSpeaking { playCurrentSystemSegment(from: currentCharacterPosition) }
        }
    }

    func speak(_ text: String, continuesAcrossChapters: Bool = false, characterOffset: Int = 0, startsPaused: Bool = false) {
        stop(preservingNowPlaying: isBetweenSegments)
        errorMessage = nil
        configureProgress()
        systemSegments = progress.segments(text, offset: characterOffset, online: false, byParagraph: !readByPage)
        guard !systemSegments.isEmpty, activateAudioSession() else { stop(); return }
        isBetweenSegments = false
        isBuffering = false
        isSpeaking = false
        self.continuesAcrossChapters = continuesAcrossChapters
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        systemSegmentIndex = 0
        self.characterOffset = max(characterOffset, 0)
        currentCharacterPosition = self.characterOffset + systemSegments[0].range.location
        progress.segmentStart = currentCharacterPosition
        if startsPaused { isPaused = true; updateNowPlaying() }
        else { playCurrentSystemSegment() }
    }

    func speakHTTP(
        engine: HttpTTS,
        text: String,
        continuesAcrossChapters: Bool = false,
        characterOffset: Int = 0,
        startsPaused: Bool = false, followingPages: [ReaderSpeechSegment] = [], nextChapter: (() -> Void)? = nil
    ) {
        stop(preservingHTTPPrefetch: prefetchEngine == engine && prefetchRate == (followsSystemRate ? 10 : speechRate + 5),
             preservingNowPlaying: isBetweenSegments)
        errorMessage = nil
        httpEngine = engine
        if !readByPage || characterOffset == 0 { nextChapterSegments = [] }
        followingPageSegments = followingPages
        onApproachingChapterEnd = nextChapter
        configureProgress()
        httpSegments = progress.segments(text, offset: characterOffset, online: true)
        guard !httpSegments.isEmpty, activateAudioSession() else { stop(); return }
        isBetweenSegments = false
        isBuffering = false
        isSpeaking = false
        self.continuesAcrossChapters = continuesAcrossChapters
        httpSegmentIndex = 0
        self.characterOffset = max(characterOffset, 0)
        currentCharacterPosition = self.characterOffset + httpSegments[0].range.location
        prefetchEngine = engine
        prefetchRate = followsSystemRate ? 10 : speechRate + 5
        progress.segmentStart = currentCharacterPosition
        if startsPaused { isPaused = true; updateNowPlaying() }
        else { isSpeaking = true; playCurrentHTTPSegment() }
    }

    func prefetchHTTP(engine: HttpTTS, text: String, title: String = "") {
        guard httpEngine == engine, isSpeaking || isPaused else { return }
        var next = ReaderSpeechProgress()
        next.prepare(text, title: title)
        nextChapterSegments = Array(next.segments(text, offset: 0, online: true).prefix(2))
        if audioPlayer != nil || streamPlayer != nil { scheduleHTTPPrefetch() }
    }

    func pauseOrResume(text: String, continuesAcrossChapters: Bool = false) {
        if isPaused {
            resumePlayback()
        } else if isSpeaking {
            pausePlayback()
        } else {
            speak(text, continuesAcrossChapters: continuesAcrossChapters)
        }
    }

    func pauseOrResumeHTTP(engine: HttpTTS, text: String, continuesAcrossChapters: Bool = false) {
        if isPaused { resumePlayback() }
        else if isSpeaking { pausePlayback() }
        else {
            speakHTTP(engine: engine, text: text, continuesAcrossChapters: continuesAcrossChapters)
        }
    }


    private func activateAudioSession() -> Bool {
        if !publishesNowPlaying, Self.nowPlayingOwner != nil { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: ignoresAudioFocus ? [.mixWithOthers] : [])
            try session.setActive(true)
            Self.audioSessionOwner = self
            if publishesNowPlaying, Self.nowPlayingOwner !== self {
                Self.nowPlayingOwner?.removeRemoteCommands()
                Self.nowPlayingOwner = self
                installRemoteCommands()
            }
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    private func pausePlayback() {
        if let audioPlayer, audioPlayer.isPlaying {
            audioPlayer.pause()
        } else if let streamPlayer {
            streamPlayer.pause()
        } else if !systemSegments.isEmpty {
            synthesizer.pauseSpeaking(at: .word)
        } else if httpTask != nil {
            httpTask?.cancel()
            httpTask = nil
        } else if !isBetweenSegments {
            return
        }
        progress.pauseClock()
        isPaused = true
        isSpeaking = false
        isBuffering = false
        updateNowPlaying()
    }

    private func resumePlayback() {
        guard isPaused else { return }
        guard activateAudioSession() else { stop(); return }
        if isBetweenSegments {
            isSpeaking = true
            isBuffering = true
        } else if httpRateChangedWhilePaused {
            httpRateChangedWhilePaused = false
            playCurrentHTTPSegment(preservingPosition: true)
        } else if let audioPlayer {
            guard audioPlayer.play() else {
                errorMessage = "在线朗读播放失败"
                stop()
                return
            }
            isSpeaking = true
        } else if let streamPlayer {
            streamPlayer.play()
            isBuffering = streamPlayer.timeControlStatus != .playing
            isSpeaking = true
        } else if synthesizer.isPaused {
            progress.resumeClock()
            synthesizer.continueSpeaking()
            isSpeaking = true
        } else if currentUtterance != nil {
            isSpeaking = true
        } else if systemSegments.indices.contains(systemSegmentIndex) {
            playCurrentSystemSegment(from: currentCharacterPosition)
        } else if httpEngine != nil, httpSegments.indices.contains(httpSegmentIndex) {
            isSpeaking = true
            playCurrentHTTPSegment()
        } else {
            return
        }
        isPaused = false
        updateNowPlaying()
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in self?.handleAudioInterruption(type: type, options: options) }
        })
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in self?.handleRouteChange(reason: reason) }
        })
    }

    private func handleAudioInterruption(type raw: UInt?, options rawOptions: UInt) {
        guard let raw,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            if ignoresAudioFocus && !pausesForPhoneCalls { return }
            resumesAfterInterruption = isSpeaking
            if isSpeaking { pausePlayback() }
        case .ended:
            if ignoresAudioFocus && !pausesForPhoneCalls { return }
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            if resumesAfterInterruption, options.contains(.shouldResume) { resumePlayback() }
            resumesAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reason raw: UInt?) {
        guard let raw,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        if isSpeaking { pausePlayback() }
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        addRemoteTarget(center.playCommand) { $0.resumePlayback() }
        addRemoteTarget(center.pauseCommand) { if $0.isSpeaking { $0.pausePlayback() } }
        addRemoteTarget(center.togglePlayPauseCommand) { controller in
            controller.isPaused ? controller.resumePlayback() : controller.pausePlayback()
        }
        addRemoteTarget(center.stopCommand) { controller in
            controller.stop()
            controller.onRemoteStop?()
        }
        addRemoteTarget(center.nextTrackCommand) { $0.onNextChapter?() }
        addRemoteTarget(center.previousTrackCommand) { $0.onPreviousChapter?() }
        remoteCommandTargets.append(progressSeekTarget(center.changePlaybackPositionCommand))
    }

    private func removeRemoteCommands() {
        remoteCommandTargets.forEach { command, target in
            command.removeTarget(target)
            command.isEnabled = false
        }
        remoteCommandTargets.removeAll()
    }

    private func addRemoteTarget(_ command: MPRemoteCommand, action: @escaping @MainActor @Sendable (ReaderSpeechController) -> Void) {
        let target = command.addTarget { @Sendable [weak self] _ in
            guard self != nil else { return .noSuchContent }
            Task { @MainActor [weak self] in
                guard let self, Self.nowPlayingOwner === self else { return }
                action(self)
            }
            return .success
        }
        remoteCommandTargets.append((command, target))
    }

    func nextSegment() {
        guard isSpeaking || isPaused else { return }
        skipForward()
    }

    func previousSegment() {
        guard isSpeaking || isPaused else { return }
        skipBackward()
    }

    private func playCurrentSystemSegment(from position: Int? = nil) {
        guard systemSegments.indices.contains(systemSegmentIndex) else {
            finishNaturally()
            return
        }
        let segment = systemSegments[systemSegmentIndex]
        let start = characterOffset + segment.range.location
        let text = segment.text as NSString
        let offset = min(max((position ?? start) - start, 0), text.length - 1)
        utteranceOffset = text.rangeOfComposedCharacterSequence(at: offset).location
        let utterance = AVSpeechUtterance(string: text.substring(from: utteranceOffset))
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier)
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
        let multiplier = followsSystemRate ? 1 : Float(speechRate + 5) / 10
        utterance.rate = min(
            max(AVSpeechUtteranceDefaultSpeechRate * multiplier, AVSpeechUtteranceMinimumSpeechRate),
            AVSpeechUtteranceMaximumSpeechRate
        )
        utterance.pitchMultiplier = 1
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiMuteSpeech") { utterance.volume = 0 }
        #endif
        progress.segmentStart = start + utteranceOffset
        progress.resetClock()
        currentUtterance = utterance
        synthesizer.speak(utterance)
        currentCharacterPosition = start + utteranceOffset
        currentRange = NSRange(location: start, length: segment.range.length)
        isSpeaking = true
        isPaused = false
        updateNowPlaying()
    }

    private func skipForward() {
        if httpEngine != nil, httpSegmentIndex + 1 < httpSegments.count {
            stopCurrentHTTPPlayback()
            httpSegmentIndex += 1
            playCurrentHTTPSegment()
        } else if !systemSegments.isEmpty, systemSegmentIndex + 1 < systemSegments.count {
            changeSystemSegment(to: systemSegmentIndex + 1)
        } else {
            onNextChapter?()
        }
    }

    private func skipBackward() {
        if httpEngine != nil, httpSegmentIndex > 0 {
            stopCurrentHTTPPlayback()
            httpSegmentIndex -= 1
            playCurrentHTTPSegment()
        } else if !systemSegments.isEmpty, systemSegmentIndex > 0 {
            changeSystemSegment(to: systemSegmentIndex - 1)
        } else {
            onPreviousChapter?()
        }
    }

    private func stopCurrentHTTPPlayback() {
        playbackProgressTask?.cancel(); playbackProgressTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        streamPlayer?.pause()
        streamLoader?.cancel()
        streamPlayer = nil
        streamLoader = nil
        streamStatus = nil
        streamPlaybackStatus = nil
        if let streamCompletionToken {
            NotificationCenter.default.removeObserver(streamCompletionToken)
            self.streamCompletionToken = nil
        }
        if let streamFailureToken { NotificationCenter.default.removeObserver(streamFailureToken); self.streamFailureToken = nil }
        httpTask?.cancel()
        httpTask = nil
    }

    private func changeSystemSegment(to index: Int) {
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        systemSegmentIndex = index
        playCurrentSystemSegment()
    }

    private func loadArtwork(from value: String?) {
        guard publishesNowPlaying, coverURL != value else { return }
        coverURL = value
        artworkTask?.cancel()
        artwork = nil
        guard let value else { return }
        if value.hasPrefix("data:image/"), let comma = value.firstIndex(of: ","),
           let data = Data(base64Encoded: String(value[value.index(after: comma)...])),
           let image = UIImage(data: data) {
            artwork = Self.nowPlayingArtwork(image)
        } else if let url = URL(string: value), ["http", "https"].contains(url.scheme ?? "") {
            artworkTask = Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      !Task.isCancelled, let image = UIImage(data: data), let self else { return }
                self.artwork = Self.nowPlayingArtwork(image)
                self.updateNowPlaying()
            }
        }
    }

    private func configureProgress() {
        guard publishesNowPlaying else { return }
        let voice = httpEngine == nil
            ? (AVSpeechSynthesisVoice(identifier: voiceIdentifier) ?? AVSpeechSynthesisVoice(language: "zh-CN"))?.identifier ?? voiceIdentifier
            : onlineVoice
        progress.configure(engine: httpEngine.map { String($0.id) } ?? "system",
                           voice: voice, rate: followsSystemRate ? 10 : speechRate + 5)
    }

    private func updateNowPlaying() {
        guard Self.nowPlayingOwner === self else { return }
        var info = Self.nowPlayingInfo(
            book: bookName, author: author, chapter: chapterTitle, isPlaying: isSpeaking && !isBuffering,
            artwork: isPrivateBook ? nil : (artwork ?? Self.appArtwork)
        )
        let seconds = audioPlayer?.currentTime ?? streamPlayer?.currentTime().seconds ?? (httpEngine == nil ? progress.systemSeconds : 0)
        progress.publish(info: &info, segmentSeconds: seconds)
    }

    private func playCurrentHTTPSegment(buffered: Bool = false, resumeTime: Double = 0, startsPaused: Bool = false,
                                        recoveryError: Error? = nil, preservingPosition: Bool = false) {
        guard let engine = httpEngine, httpSegments.indices.contains(httpSegmentIndex) else {
            stop()
            return
        }
        let segment = httpSegments[httpSegmentIndex]
        let text = segment.text
        stopCurrentHTTPPlayback()
        let (prefetched, ready) = buffer.take(text)
        progress.segmentStart = characterOffset + segment.range.location
        let rate = followsSystemRate ? 10 : speechRate + 5
        let session = sessionID
        isSpeaking = true; isPaused = false; isBuffering = !ready
        if isBuffering { updateNowPlaying() }
        httpTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let prefetched {
                    let audio = try await withTaskCancellationHandler(operation: { try await prefetched.value }, onCancel: { prefetched.cancel() })
                    try Task.checkCancellation()
                    guard sessionID == session else { return }
                    try playBufferedHTTPAudio(audio.data, at: resumeTime)
                } else {
                    let audio = try await buffer.request(service: httpService, engine: engine, text: text, rate: rate,
                                                         streaming: streamsHTTPAudio && !buffered, reader: publishesNowPlaying, after: recoveryError)
                    try Task.checkCancellation()
                    guard sessionID == session else { return }
                    switch audio {
                    case .stream(let stream): playIncrementalHTTPStream(stream)
                    case .data(let data): try playBufferedHTTPAudio(data, at: resumeTime)
                    }
                }
                if resumeTime == 0, !preservingPosition { currentCharacterPosition = characterOffset + segment.range.location }
                currentRange = NSRange(location: characterOffset + segment.range.location, length: segment.range.length)
                scheduleHTTPPrefetch()
                trackHTTPProgress(segment: segment)
                isPaused = false
                if streamPlayer == nil { isBuffering = false }
                updateNowPlaying()
                if !isSpeaking { throw CocoaError(.fileReadCorruptFile) }
                if startsPaused { pausePlayback() }
            } catch is CancellationError {
                return
            } catch {
                guard sessionID == session, !Task.isCancelled else { return }
                if let failure = error as? ReaderSpeechBuffer.Exhausted {
                    buffer.clear()
                    currentCharacterPosition = progress.segmentStart
                    isPaused = true
                    isSpeaking = false
                    isBuffering = false
                    updateNowPlaying()
                    Toast.reportFailure("网络不佳，朗读已暂停", category: "朗读", subject: engine.name,
                                        reason: "段 \(httpSegmentIndex + 1)，错误码 \(failure.code)")
                    return
                }
                errorMessage = error.localizedDescription
                stop()
            }
        }
    }

    private func trackHTTPProgress(segment: ReaderSpeechSegment) {
        let text = segment.text as NSString
        playbackProgressTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self else { return }
                guard isSpeaking, !isPaused, !isBuffering else { continue }
                let time = audioPlayer?.currentTime ?? streamPlayer?.currentTime().seconds ?? 0
                let duration = audioPlayer?.duration ?? streamPlayer?.currentItem?.duration.seconds ?? 0
                guard duration.isFinite, duration > 0, time.isFinite, text.length > 0 else { continue }
                // shortcut: HTTP page following estimates position from audio time; use timestamps when the service provides them.
                let location = min(Int(Double(text.length) * max(min(time / duration, 1), 0)), text.length - 1)
                currentCharacterPosition = max(currentCharacterPosition, characterOffset + segment.range.location + text.rangeOfComposedCharacterSequence(at: location).location)
            }
        }
    }

    private func playBufferedHTTPAudio(_ data: Data, at time: Double = 0) throws {
        let player = try AVAudioPlayer(data: data)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiMuteSpeech") { player.volume = 0 }
        #endif
        player.delegate = self
        if time > 0 { player.currentTime = min(time, player.duration) }
        audioPlayer = player
        isSpeaking = player.play()
    }

    private func playIncrementalHTTPStream(_ stream: HttpTTSAudioStream) {
        let url = URL(string: "legado-tts-stream://audio/\(UUID().uuidString)")!
        let asset = AVURLAsset(url: url)
        let loader = IncrementalAudioResourceLoader(stream: stream)
        loader.install(on: asset)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiMuteSpeech") { player.isMuted = true }
        #endif
        streamLoader = loader
        streamPlayer = player
        let identity = ObjectIdentifier(item)
        streamCompletionToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let current = self.streamPlayer?.currentItem, ObjectIdentifier(current) == identity else { return }
                self.incrementalPlayerDidFinish()
            }
        }
        streamFailureToken = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "在线朗读播放失败"
            Task { @MainActor in self?.streamFailed(identity: identity, message: message) }
        }
        streamStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "在线音频无法播放"
            Task { @MainActor in self?.streamFailed(identity: identity, message: message) }
        }
        streamPlaybackStatus = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, let player = self.streamPlayer, let current = player.currentItem,
                      ObjectIdentifier(current) == identity else { return }
                let buffering = player.timeControlStatus != .playing && !self.isPaused
                guard self.isBuffering != buffering else { return }
                self.isBuffering = buffering
                self.updateNowPlaying()
            }
        }
        player.play()
        isSpeaking = true
    }

    private func incrementalPlayerDidFinish() {
        progress.finished(characters: httpSegments[httpSegmentIndex].text.count, seconds: streamPlayer?.currentTime().seconds ?? 0)
        stopCurrentHTTPPlayback()
        httpSegmentIndex += 1
        if httpSegmentIndex < httpSegments.count { playCurrentHTTPSegment() }
        else { finishNaturally() }
    }

    private func streamFailed(identity: ObjectIdentifier, message: String) {
        guard let current = streamPlayer?.currentItem, ObjectIdentifier(current) == identity else { return }
        let time = streamPlayer?.currentTime().seconds ?? 0
        let error = streamLoader?.transferError
        if publishesNowPlaying, error.flatMap(ReaderSpeechBuffer.retryCode) == nil {
            errorMessage = String(message.prefix(160)); stop(); return
        }
        playCurrentHTTPSegment(buffered: true, resumeTime: time.isFinite ? time : 0, startsPaused: isPaused, recoveryError: error)
    }

    private func scheduleHTTPPrefetch() {
        guard let engine = httpEngine else { return }
        let rate = followsSystemRate ? 10 : speechRate + 5
        let remaining = Array(httpSegments.dropFirst(httpSegmentIndex + 1).prefix(8)) + followingPageSegments
        if remaining.count <= 2, nextChapterSegments.isEmpty {
            let action = onApproachingChapterEnd
            onApproachingChapterEnd = nil
            action?()
        }
        let depth = publishesNowPlaying ? ReaderSpeechBuffer.depth(lengths: remaining.prefix(8).map { $0.text.count }, cps: progress.cps) : 2
        let upcoming = Array(remaining.prefix(depth)) + (remaining.count <= 2 ? nextChapterSegments : [])
        buffer.schedule(upcoming: upcoming.map(\.text), current: httpSegments[httpSegmentIndex].text,
                        engine: engine, rate: rate, service: httpService, reader: publishesNowPlaying)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === audioPlayer else { return }
        audioPlayer = nil
        guard flag else {
            errorMessage = "朗读服务音频播放失败"
            stop()
            return
        }
        progress.finished(characters: httpSegments[httpSegmentIndex].text.count, seconds: player.duration)
        httpSegmentIndex += 1
        if httpSegmentIndex < httpSegments.count {
            playCurrentHTTPSegment()
        } else {
            finishNaturally()
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        guard player === audioPlayer else { return }
        errorMessage = error?.localizedDescription ?? "在线朗读音频无法解码"
        stop()
    }

    private func finishNaturally() {
        if let last = (httpEngine == nil ? systemSegments : httpSegments).last {
            progress.segmentStart = characterOffset + NSMaxRange(last.range)
            progress.resetClock()
        }
        let shouldContinue = continuesAcrossChapters
        stop(preservingHTTPPrefetch: shouldContinue, preservingNowPlaying: shouldContinue)
        if shouldContinue { completionCount += 1 }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        progress.finished(characters: utterance.speechString.count, seconds: progress.systemSeconds)
        systemSegmentIndex += 1
        if systemSegmentIndex < systemSegments.count { playCurrentSystemSegment() }
        else { finishNaturally() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance, systemSegments.indices.contains(systemSegmentIndex) else { return }
        currentCharacterPosition = characterOffset + systemSegments[systemSegmentIndex].range.location + utteranceOffset + range.location
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        if isPaused { synthesizer.pauseSpeaking(at: .immediate) } else { progress.resumeClock() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        guard !synthesizer.isSpeaking else { return }
        stop()
        onRemoteStop?()
    }
}
