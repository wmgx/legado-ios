import Foundation
#if SWIFT_PACKAGE
import LegadoCore
#endif

@MainActor
final class ReaderSpeechBuffer {
    struct Exhausted: Error { let code: Int }

    static func retryCode(_ error: Error) -> Int? {
        switch error {
        case HTTPClientError.statusResponse(let response): return (500..<600).contains(response.statusCode) ? response.statusCode : nil
        case HTTPClientError.statusCode(let code): return (500..<600).contains(code) ? code : nil
        case let error as URLError: return HttpTTSService.isRetryable(error) ? error.errorCode : nil
        default: return nil
        }
    }

    static func retry<T>(after initialError: Error? = nil, sleep: @MainActor (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0 * 1_000_000_000) },
                         operation: @MainActor () async throws -> T) async throws -> T {
        var first = initialError
        var delay: UInt64 = 1
        while true {
            try Task.checkCancellation()
            do {
                if let error = first { first = nil; throw error }
                return try await operation()
            } catch {
                guard let code = retryCode(error) else { throw error }
                guard delay <= 4 else { throw Exhausted(code: code) }
                try await sleep(delay)
                delay *= 2
            }
        }
    }

    static func depth(lengths: [Int], cps: Double) -> Int {
        var seconds = 0.0
        for (index, length) in lengths.prefix(8).enumerated() {
            seconds += Double(length) / cps
            if index >= 2, seconds >= 45 { return index + 1 }
        }
        return min(8, lengths.count)
    }

    private final class Readiness { var started = false; var complete = false }
    private var prefetchedAudio: [String: (task: Task<HttpTTSAudio, Error>, readiness: Readiness)] = [:]

    func clear() {
        prefetchedAudio.values.forEach { $0.task.cancel() }
        prefetchedAudio.removeAll()
    }

    func take(_ text: String) -> (Task<HttpTTSAudio, Error>?, Bool) {
        if let value = prefetchedAudio.removeValue(forKey: text) {
            if value.readiness.started { return (value.task, value.readiness.complete) }
            value.task.cancel()
        }
        // A seek can promote a segment still queued behind unrelated lookahead.
        // Keep completed audio, but free the network for the new foreground request.
        for (key, value) in prefetchedAudio where !value.readiness.complete {
            value.task.cancel()
            prefetchedAudio.removeValue(forKey: key)
        }
        return (nil, false)
    }

    func schedule(upcoming: [String], current: String, engine: HttpTTS, rate: Int, service: HttpTTSService, reader: Bool) {
        let needed = Set(upcoming + [current])
        for text in Array(prefetchedAudio.keys) where !needed.contains(text) {
            prefetchedAudio.removeValue(forKey: text)?.task.cancel()
        }
        for text in upcoming where prefetchedAudio[text] == nil {
            let readiness = Readiness()
            let load: @MainActor () async throws -> HttpTTSAudio = {
                readiness.started = true
                let audio: HttpTTSAudio
                if reader {
                    audio = try await Self.readRequest {
                        try await service.audio(engine: engine, text: text, speechRate: rate, singleAttempt: true)
                    }
                } else { audio = try await service.audio(engine: engine, text: text, speechRate: rate) }
                try Task.checkCancellation()
                readiness.complete = true
                return audio
            }
            let task = reader ? enqueue(load) : Task { try await load() }
            prefetchedAudio[text] = (task, readiness)
        }
    }

    // The foreground request owns one lane. Lookahead uses the other, in reading order.
    private var tail: Task<Void, Never>?
    private func enqueue(_ load: @escaping @MainActor () async throws -> HttpTTSAudio) -> Task<HttpTTSAudio, Error> {
        let previous = tail
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await load()
        }
        tail = Task { _ = await task.result }
        return task
    }

    // A network-wide timeout override must not extend a reading segment's deadline.
    private static func readRequest<T: Sendable>(after error: Error? = nil,
                                                  _ operation: @escaping @MainActor @Sendable () async throws -> T) async throws -> T {
        try await retry(after: error) {
            #if DEBUG
            try await injectFault()
            #endif
            return try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask { try await operation() }
                group.addTask {
                    try await Task.sleep(nanoseconds: 15_000_000_000)
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
    }

    #if DEBUG
    private static let fault: String = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-SpeechFault"), arguments.indices.contains(i + 1) else { return "" }
        return arguments[i + 1]
    }()
    private static var failures = fault.hasPrefix("fail=") ? Int(fault.dropFirst(5)) ?? 0 : 0
    static func injectFault() async throws {
        if failures > 0 { failures -= 1; throw URLError(.timedOut) }
        if fault.hasPrefix("delay="), let seconds = Double(fault.dropFirst(6)), seconds > 0, seconds <= 300 {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    }
    #endif
}

#if os(iOS) && !SWIFT_PACKAGE
extension ReaderSpeechSegment {
    static func online(_ text: String) -> [Self] {
        split(text, maximumUTF16Length: httpMaximumLength, byParagraph: false, firstMaximumUTF16Length: httpFirstMaximumLength)
    }
}

extension ReaderView {
    func prefetchNextChapterSpeech(engine: HttpTTS) {
        let index = speechChapterIndex ?? model.currentIndex
        let generation = speechStartGeneration
        let chapter = model.chapterLoadGeneration
        Task {
            guard let content = await model.nextSpeechContent(
                after: index, rules: model.usesReplaceRules ? replaceRules.rules : []
            ), selectedHTTPEngine?.id == engine.id, generation == speechStartGeneration,
               chapter == model.chapterLoadGeneration, index == speechChapterIndex, speech.isSpeaking || speech.isPaused else { return }
            if let next = model.nextReadableIndex(after: index) {
                speech.prefetchHTTP(engine: engine, text: content, title: model.displayed(model.chapters[next].title))
            }
        }
    }

    func upcomingSpeechPages(after index: Int) -> [ReaderSpeechSegment] {
        let chapter = speechChapterText as NSString
        var segments: [ReaderSpeechSegment] = []
        for range in speechPageRanges.dropFirst(index + 1) where NSMaxRange(range) <= chapter.length {
            segments += speech.progress.segments(chapter.substring(with: range), offset: range.location, online: true)
            if segments.count >= 8 { break }
        }
        return Array(segments.prefix(8))
    }
}

extension ReaderSpeechBuffer {
    enum Audio: Sendable {
        case data(Data)
        case stream(HttpTTSAudioStream)
    }

    func request(service: HttpTTSService, engine: HttpTTS, text: String, rate: Int,
                 streaming: Bool, reader: Bool, after error: Error?) async throws -> Audio {
        @MainActor @Sendable func load() async throws -> Audio {
            if streaming {
                let stream = try await service.audioStream(engine: engine, text: text, speechRate: rate, singleAttempt: reader)
                if stream.isIncremental, stream.expectedContentLength ?? 0 > 0 { return .stream(stream) }
                var data = Data()
                do {
                    for try await chunk in stream.chunks { data.append(chunk) }
                } catch {
                    guard !reader, HttpTTSService.isRetryable(error) else { throw error }
                    data = try await service.audio(engine: engine, text: text, speechRate: rate).data
                }
                return .data(data)
            }
            return .data(try await service.audio(engine: engine, text: text, speechRate: rate, singleAttempt: reader).data)
        }
        guard reader else { return try await load() }
        return try await Self.readRequest(after: error) { try await load() }
    }
}
#endif
