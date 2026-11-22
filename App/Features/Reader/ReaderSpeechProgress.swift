import Foundation

struct ReaderSpeechProgress {
    var chapter = "" {
        didSet {
            if chapter != oldValue { segmentStart = 0; resetClock() }
        }
    }
    private(set) var clutter = SpeechClutter("", title: "", enabled: false)
    mutating func prepare(_ text: String, title: String, enabled: Bool = SpeechClutter.enabled) {
        chapter = text
        clutter = SpeechClutter(text, title: title, enabled: enabled)
    }

    private func spokenCount(before position: Int) -> Int {
        let source = chapter as NSString
        let prefix = NSRange(location: 0, length: min(source.length, max(0, position)))
        guard !clutter.matches.isEmpty else { return source.substring(with: prefix).count }
        return clutter.retained.reduce(0) { $0 + source.substring(with: NSIntersectionRange($1, prefix)).count }
    }
    var segmentStart = 0
    private(set) var cps = 4.5
    private var key = ""
    private var systemStarted: TimeInterval?
    private var accumulated: TimeInterval = 0
    private static let storage = "readerSpeechVoiceSpeeds"

    mutating func configure(engine: String, voice: String, rate: Int) {
        key = "\(engine)/\(voice)/\(rate)"
        let history = UserDefaults.standard.dictionary(forKey: Self.storage) as? [String: [String: Double]]
        cps = history?[key]?["cps"] ?? 4.5 * Double(rate) / 10
    }

    mutating func finished(characters: Int, seconds: Double) {
        guard seconds.isFinite, seconds > 0, characters > 0, !key.isEmpty else { return }
        cps = cps * 0.7 + Double(characters) / seconds * 0.3
        var history = UserDefaults.standard.dictionary(forKey: Self.storage) as? [String: [String: Double]] ?? [:]
        history[key] = ["cps": cps, "updated": Date().timeIntervalSince1970]
        if history.count > 50, let oldest = history.min(by: { ($0.value["updated"] ?? 0) < ($1.value["updated"] ?? 0) }) {
            history.removeValue(forKey: oldest.key)
        }
        UserDefaults.standard.set(history, forKey: Self.storage)
    }

    mutating func resetClock() { systemStarted = nil; accumulated = 0 }
    mutating func resumeClock() { if systemStarted == nil { systemStarted = ProcessInfo.processInfo.systemUptime } }
    mutating func pauseClock() { accumulated = systemSeconds; systemStarted = nil }
    var systemSeconds: Double { accumulated + (systemStarted.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0) }
    var duration: Double { Double(spokenCount(before: chapter.utf16.count)) / cps }
    func elapsed(segmentSeconds: Double) -> Double {
        return min(duration, Double(spokenCount(before: segmentStart)) / cps + (segmentSeconds.isFinite ? max(0, segmentSeconds) : 0))
    }

    func sentenceStart(seconds: Double) -> Int {
        if !clutter.matches.isEmpty && seconds.isFinite {
            var remaining = Int(min(Double(max(0, spokenCount(before: chapter.utf16.count) - 1)), max(0, seconds * cps)))
            for span in clutter.retained {
                let part = (chapter as NSString).substring(with: span)
                if remaining < part.count { return span.location + sentenceStart(in: part, count: remaining) }
                remaining -= part.count
            }
            return 0
        }
        guard seconds.isFinite else { return 0 }
        return sentenceStart(in: chapter, count: Int(min(Double(max(0, chapter.count - 1)), max(0, seconds * cps))))
    }

    private func sentenceStart(in chapter: String, count: Int) -> Int {
        let text = chapter as NSString
        guard text.length > 0 else { return 0 }
        let boundaries = CharacterSet(charactersIn: "。！？…；").union(.newlines)
        let content = boundaries.union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: "”’」』）》】〉")).inverted
        let target = chapter.index(chapter.startIndex, offsetBy: count).utf16Offset(in: chapter)
        let previous = text.rangeOfCharacter(from: content, options: .backwards, range: NSRange(location: 0, length: target + 1))
        guard previous.location != NSNotFound else { return 0 }
        let delimiter = text.rangeOfCharacter(from: boundaries, options: .backwards, range: NSRange(location: 0, length: previous.location))
        let start = delimiter.location == NSNotFound ? 0 : NSMaxRange(delimiter)
        let found = text.rangeOfCharacter(from: content, range: NSRange(location: start, length: text.length - start))
        return found.location == NSNotFound ? 0 : found.location
    }
}

#if os(iOS) && !SWIFT_PACKAGE
@preconcurrency import MediaPlayer
import UIKit

extension ReaderSpeechController {
    func progressSeekTarget(_ seek: MPChangePlaybackPositionCommand) -> (MPRemoteCommand, Any) {
        seek.isEnabled = true
        let target = seek.addTarget { @Sendable [weak self] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime, seconds.isFinite else { return .commandFailed }
            Task { @MainActor [weak self] in
                self?.seekPlayback(to: seconds)
            }
            return .success
        }
        return (seek, target)
    }

    func seekPlayback(to seconds: Double) {
        guard Self.nowPlayingOwner === self, !progress.chapter.isEmpty, seconds.isFinite else { return }
        onSeek?(progress.sentenceStart(seconds: seconds), isPaused)
    }

    nonisolated static func nowPlayingArtwork(_ image: UIImage) -> MPMediaItemArtwork {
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
}

extension ReaderSpeechProgress {
    func publish(info: inout [String: Any], segmentSeconds: Double) {
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed(segmentSeconds: segmentSeconds)
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        #if DEBUG
        let written = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let diagnostic = "duration=\(written[MPMediaItemPropertyPlaybackDuration] ?? "nil") elapsed=\(written[MPNowPlayingInfoPropertyElapsedPlaybackTime] ?? "nil") rate=\(written[MPNowPlayingInfoPropertyPlaybackRate] ?? "nil")"
        DiagnosticLog.shared.record(category: "Now Playing", message: diagnostic)
        #endif
    }
}

extension ReaderView {
    func seekSpeech(to position: Int, paused: Bool) {
        speech.stop(preservingHTTPPrefetch: true, preservingNowPlaying: true)
        if readAloudByPage, let page = speechPageRanges.firstIndex(where: { position < NSMaxRange($0) }) {
            speechPageIndex = page
            speakPage(at: page, from: position, startsPaused: paused)
        } else {
            speakChapterText(from: position, startsPaused: paused)
        }

    }
}
#endif
