@preconcurrency import AVFoundation
import Foundation
import UniformTypeIdentifiers

struct ReaderSpeechSegment: Sendable {
    let text: String
    let range: NSRange

    /// 在线朗读首段更短：服务通常整段合成后才返回，首段越短越快出声；后续段落保持长段，减少请求与段间停顿，由预取覆盖等待。
    static let httpMaximumLength = 1000
    static let httpFirstMaximumLength = 64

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

final class IncrementalAudioResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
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

    var transferError: Error? { queue.sync { failure } }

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
