@preconcurrency import AVFoundation
@preconcurrency import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

struct ReaderSpeechSegment: Sendable {
    let text: String
    let range: NSRange

    /// 在线朗读首段更短：服务通常整段合成后才返回，首段越短越快出声；后续段落保持长段，减少请求与段间停顿，由预取覆盖等待。
    static let httpMaximumLength = 1000
    static let httpFirstMaximumLength = 150

    static func split(_ text: String, maximumUTF16Length: Int = 1000, byParagraph: Bool = true,
                      firstMaximumUTF16Length: Int? = nil) -> [Self] {
        let source = text as NSString
        let regularLimit = max(maximumUTF16Length, 16)
        let boundaries: [CharacterSet] = [.newlines, CharacterSet(charactersIn: "。！？.!?"), CharacterSet(charactersIn: "；;，, \t")]
        var result: [Self] = []
        var location = 0
        while location < source.length {
            let paragraph = byParagraph ? source.paragraphRange(for: NSRange(location: location, length: 0))
                : NSRange(location: location, length: source.length - location)
            let first = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: paragraph)
            if first.location != NSNotFound {
                let last = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards, range: paragraph)
                let end = NSMaxRange(last)
                var start = first.location
                while start < end {
                    let limit = result.isEmpty ? max(min(firstMaximumUTF16Length ?? regularLimit, regularLimit), 16) : regularLimit
                    var next = min(start + limit, end)
                    if next < end {
                        next = source.rangeOfComposedCharacterSequence(at: next).location
                        if next <= start { next = NSMaxRange(source.rangeOfComposedCharacterSequence(at: start)) }
                        for characters in boundaries {
                            let boundary = source.rangeOfCharacter(from: characters, options: .backwards, range: NSRange(location: start, length: next - start))
                            if boundary.location != NSNotFound, boundary.location >= start + limit / 2 {
                                next = NSMaxRange(boundary)
                                break
                            }
                        }
                        while next < end, next - start < limit,
                              "”’」』\"'".utf16.contains(source.character(at: next)) { next += 1 }
                    }
                    let range = NSRange(location: start, length: next - start)
                    result.append(.init(text: source.substring(with: range), range: range))
                    start = next
                }
            }
            location = NSMaxRange(paragraph)
        }
        return result
    }
}

private final class IncrementalAudioResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.legado.tts.stream-loader")
    private let contentType: String?
    private let expectedLength: Int64
    private var data = Data()
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var finished = false
    private var failure: Error?
    private var consumeTask: Task<Void, Never>?

    init(stream: HttpTTSAudioStream) {
        contentType = stream.contentType
        expectedLength = stream.expectedContentLength ?? 0
        super.init()
        consumeTask = Task { [weak self] in
            do {
                for try await chunk in stream.chunks {
                    guard let self else { return }
                    self.queue.async { [weak self] in
                        self?.data.append(chunk)
                        self?.processPendingRequests()
                    }
                }
                self?.queue.async { [weak self] in
                    self?.finished = true
                    self?.processPendingRequests()
                }
            } catch {
                self?.queue.async { [weak self] in
                    self?.failure = error
                    self?.finished = true
                    self?.processPendingRequests()
                }
            }
        }
    }

    deinit { consumeTask?.cancel() }

    func cancel() {
        consumeTask?.cancel()
        queue.async { [weak self] in
            guard let self, !finished else { return }
            failure = CancellationError()
            finished = true
            processPendingRequests()
        }
    }

    func install(on asset: AVURLAsset) {
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        pending.append(loadingRequest)
        processPendingRequests()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        pending.removeAll { $0 === loadingRequest }
    }

    private func processPendingRequests() {
        pending.removeAll { request in
            if let info = request.contentInformationRequest {
                info.contentType = contentType.flatMap { UTType(mimeType: $0)?.identifier }
                info.contentLength = expectedLength
                info.isByteRangeAccessSupported = false
            }
            if let failure {
                request.finishLoading(with: failure)
                return true
            }
            guard let dataRequest = request.dataRequest else {
                if finished { request.finishLoading(); return true }
                return false
            }
            let offset = max(Int(dataRequest.currentOffset), Int(dataRequest.requestedOffset))
            if offset < data.count {
                let requestedEnd = Int(dataRequest.requestedOffset) + dataRequest.requestedLength
                let end = min(data.count, requestedEnd)
                if end > offset { dataRequest.respond(with: data.subdata(in: offset..<end)) }
            }
            let deliveredEnd = max(Int(dataRequest.currentOffset), Int(dataRequest.requestedOffset))
            let requestedEnd = Int(dataRequest.requestedOffset) + dataRequest.requestedLength
            if deliveredEnd >= requestedEnd || finished {
                request.finishLoading()
                return true
            }
            return false
        }
    }
}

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
    private static weak var nowPlayingOwner: ReaderSpeechController?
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
    private var prefetchedAudio: [String: Task<HttpTTSAudio, Error>] = [:]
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
    private var mediaButtonPerNext = false
    private var bookName = ""
    private var chapterTitle = ""
    private var author = ""
    private static let appArtwork = UIImage(named: "BrandIcon").map { nowPlayingArtwork($0) }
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
        prefetchedAudio.values.forEach { $0.cancel() }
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
            prefetchedAudio.values.forEach { $0.cancel() }; prefetchedAudio.removeAll()
            prefetchEngine = nil
        }
        nextChapterSegments = []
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
        mediaButtonPerNext: Bool = false,
        bookName: String = "",
        chapterTitle: String = "",
        author: String = "",
        coverURL: String? = nil
    ) {
        self.followsSystemRate = followsSystemRate
        self.speechRate = min(max(speechRate, 0), 45)
        self.readByPage = readByPage
        self.streamsHTTPAudio = streamsHTTPAudio
        self.voiceIdentifier = voiceIdentifier
        self.ignoresAudioFocus = ignoresAudioFocus
        self.pausesForPhoneCalls = pausesForPhoneCalls
        self.mediaButtonPerNext = mediaButtonPerNext
        self.bookName = bookName
        self.chapterTitle = chapterTitle
        self.author = author
        loadArtwork(from: coverURL)
        updateNowPlaying()
    }

    func updateRate(_ rate: Int) {
        let oldRate = followsSystemRate ? 5 : speechRate
        speechRate = rate
        followsSystemRate = false
        guard rate != oldRate, !isBetweenSegments else { return }
        if httpEngine != nil {
            prefetchedAudio.values.forEach { $0.cancel() }
            prefetchedAudio.removeAll()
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
        systemSegments = segments(for: text)
        guard !systemSegments.isEmpty, activateAudioSession() else { stop(); return }
        isBetweenSegments = false
        isBuffering = false
        isSpeaking = false
        self.continuesAcrossChapters = continuesAcrossChapters
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        systemSegmentIndex = 0
        self.characterOffset = max(characterOffset, 0)
        currentCharacterPosition = self.characterOffset + systemSegments[0].range.location
        if startsPaused { isPaused = true; updateNowPlaying() }
        else { playCurrentSystemSegment() }
    }

    func speakHTTP(
        engine: HttpTTS,
        text: String,
        continuesAcrossChapters: Bool = false,
        characterOffset: Int = 0,
        startsPaused: Bool = false
    ) {
        stop(preservingHTTPPrefetch: prefetchEngine == engine && prefetchRate == (followsSystemRate ? 10 : speechRate + 5),
             preservingNowPlaying: isBetweenSegments)
        errorMessage = nil
        httpEngine = engine
        httpSegments = ReaderSpeechSegment.split(text, maximumUTF16Length: ReaderSpeechSegment.httpMaximumLength, byParagraph: false,
                                                 firstMaximumUTF16Length: ReaderSpeechSegment.httpFirstMaximumLength)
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
        if startsPaused { isPaused = true; scheduleHTTPPrefetch(); updateNowPlaying() }
        else { isSpeaking = true; playCurrentHTTPSegment() }
    }

    func prefetchHTTP(engine: HttpTTS, text: String, limit: Int = 2) {
        guard httpEngine == engine, isSpeaking || isPaused else { return }
        nextChapterSegments = Array(ReaderSpeechSegment.split(text, maximumUTF16Length: ReaderSpeechSegment.httpMaximumLength, byParagraph: false,
                                                              firstMaximumUTF16Length: ReaderSpeechSegment.httpFirstMaximumLength).prefix(min(max(limit, 0), 2)))
        scheduleHTTPPrefetch()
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

    private func segments(for text: String) -> [ReaderSpeechSegment] {
        ReaderSpeechSegment.split(text, byParagraph: !readByPage)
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
        addRemoteTarget(center.nextTrackCommand) { controller in
            if controller.mediaButtonPerNext { controller.onNextChapter?() }
            else { controller.skipForward() }
        }
        addRemoteTarget(center.previousTrackCommand) { controller in
            if controller.mediaButtonPerNext { controller.onPreviousChapter?() }
            else { controller.skipBackward() }
        }
    }

    func updateChapterCommands(_ enabled: Bool) {
        mediaButtonPerNext = enabled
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

    private nonisolated static func nowPlayingArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    nonisolated static func nowPlayingInfo(book: String, author: String, chapter: String, isPlaying: Bool,
                                           artwork: MPMediaItemArtwork?) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: chapter,
            MPMediaItemPropertyAlbumTitle: book,
            MPMediaItemPropertyArtist: author,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1 : 0
        ]
        info[MPMediaItemPropertyArtwork] = artwork
        return info
    }

    private func updateNowPlaying() {
        guard Self.nowPlayingOwner === self else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = Self.nowPlayingInfo(
            book: bookName, author: author, chapter: chapterTitle, isPlaying: isSpeaking && !isBuffering,
            artwork: artwork ?? Self.appArtwork
        )
    }

    private func playCurrentHTTPSegment(buffered: Bool = false, resumeTime: Double = 0, startsPaused: Bool = false,
                                        recoveryError: String? = nil, preservingPosition: Bool = false) {
        guard let engine = httpEngine, httpSegments.indices.contains(httpSegmentIndex) else {
            stop()
            return
        }
        let segment = httpSegments[httpSegmentIndex]
        let text = segment.text
        stopCurrentHTTPPlayback()
        let prefetched = prefetchedAudio.removeValue(forKey: text)
        let rate = followsSystemRate ? 10 : speechRate + 5
        let session = sessionID
        isSpeaking = true; isPaused = false; isBuffering = true
        updateNowPlaying()
        httpTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let prefetched {
                    let audio = try await withTaskCancellationHandler(operation: { try await prefetched.value }, onCancel: { prefetched.cancel() })
                    try Task.checkCancellation()
                    guard sessionID == session else { return }
                    try playBufferedHTTPAudio(audio.data, at: resumeTime)
                } else if streamsHTTPAudio && !buffered {
                    let stream = try await httpService.audioStream(engine: engine, text: text, speechRate: rate)
                    try Task.checkCancellation()
                    guard sessionID == session else { return }
                    if stream.isIncremental, stream.expectedContentLength ?? 0 > 0 {
                        playIncrementalHTTPStream(stream)
                    } else {
                        var data = Data()
                        do {
                            for try await chunk in stream.chunks { data.append(chunk) }
                        } catch {
                            guard HttpTTSService.isRetryable(error) else { throw error }
                            data = try await httpService.audio(engine: engine, text: text, speechRate: rate).data
                        }
                        try Task.checkCancellation()
                        try playBufferedHTTPAudio(data)
                    }
                } else {
                    let audio = try await httpService.audio(engine: engine, text: text, speechRate: rate)
                    try Task.checkCancellation()
                    try playBufferedHTTPAudio(audio.data, at: resumeTime)
                }
                if resumeTime == 0, !preservingPosition { currentCharacterPosition = characterOffset + segment.range.location }
                currentRange = NSRange(location: characterOffset + segment.range.location, length: segment.range.length)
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
                errorMessage = recoveryError.map { String($0.prefix(160)) + "；重试失败：" + error.localizedDescription } ?? error.localizedDescription
                stop()
            }
        }
        scheduleHTTPPrefetch()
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
        player.prepareToPlay()
        player.currentTime = min(max(time, 0), player.duration)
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
                self.isBuffering = player.timeControlStatus != .playing && !self.isPaused
                self.updateNowPlaying()
            }
        }
        player.play()
        isSpeaking = true
    }

    private func incrementalPlayerDidFinish() {
        stopCurrentHTTPPlayback()
        httpSegmentIndex += 1
        if httpSegmentIndex < httpSegments.count { playCurrentHTTPSegment() }
        else { finishNaturally() }
    }

    private func streamFailed(identity: ObjectIdentifier, message: String) {
        guard let current = streamPlayer?.currentItem, ObjectIdentifier(current) == identity else { return }
        let time = streamPlayer?.currentTime().seconds ?? 0
        // shortcut: recovery seeks by audio time; exact word alignment requires server timestamps.
        playCurrentHTTPSegment(buffered: true, resumeTime: time.isFinite ? time : 0, startsPaused: isPaused, recoveryError: message)
    }

    private func scheduleHTTPPrefetch() {
        guard let engine = httpEngine else { return }
        let rate = followsSystemRate ? 10 : speechRate + 5
        let upcoming = Array(httpSegments.dropFirst(httpSegmentIndex + 1).prefix(2)) + nextChapterSegments
        let needed = Set(upcoming.map(\.text) + httpSegments.dropFirst(httpSegmentIndex).prefix(1).map(\.text))
        for text in Array(prefetchedAudio.keys) where !needed.contains(text) {
            prefetchedAudio.removeValue(forKey: text)?.cancel()
        }
        for segment in upcoming where prefetchedAudio[segment.text] == nil {
            let service = httpService, text = segment.text
            prefetchedAudio[text] = Task { try await service.audio(engine: engine, text: text, speechRate: rate) }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === audioPlayer else { return }
        audioPlayer = nil
        guard flag else {
            errorMessage = "朗读服务音频播放失败"
            stop()
            return
        }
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
        let shouldContinue = continuesAcrossChapters
        stop(preservingHTTPPrefetch: shouldContinue, preservingNowPlaying: shouldContinue)
        if shouldContinue { completionCount += 1 }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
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
        if isPaused { synthesizer.pauseSpeaking(at: .immediate) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        guard !synthesizer.isSpeaking else { return }
        stop()
        onRemoteStop?()
    }
}
