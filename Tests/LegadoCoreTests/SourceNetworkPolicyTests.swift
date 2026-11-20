import Foundation
import Testing
@testable import LegadoCore

struct SourceNetworkPolicyTests {
    @Test func persistentCookieDomainGroupsSubdomains() {
        #expect(LegadoCookieStore.persistenceDomain(for: "www.example.com") == "example.com")
        #expect(LegadoCookieStore.persistenceDomain(for: "www.content.example.com") == "example.com")
        #expect(LegadoCookieStore.persistenceDomain(for: "www.biquge.com.cn") == "biquge.com.cn")
        #expect(LegadoCookieStore.persistenceDomain(for: "1.2.3.4") == "1.2.3.4")
        #expect(LegadoCookieStore.persistenceDomain(for: "localhost") == "localhost")
    }

    @Test func parsesConcurrentRateFormats() {
        let burst = SourceRateLimit(rawValue: "3/1000")
        let serial = SourceRateLimit(rawValue: "250")
        #expect(burst?.accessLimit == 3)
        #expect(burst?.intervalMilliseconds == 1_000)
        #expect(serial?.accessLimit == 1)
        #expect(serial?.intervalMilliseconds == 250)
        #expect(SourceRateLimit(rawValue: "0") == nil)
        #expect(SourceRateLimit(rawValue: "broken") == nil)
    }

    @Test func fixedWindowReservesAndReportsWait() {
        let limit = SourceRateLimit(rawValue: "2/100")!
        var window = SourceRateWindow()

        #expect(window.reserve(now: 1_000, limit: limit) == 0)
        #expect(window.reserve(now: 1_010, limit: limit) == 0)
        #expect(window.reserve(now: 1_020, limit: limit) == 80)
        #expect(window.reserve(now: 1_100, limit: limit) == 0)
    }

    @Test func cookiesAreIsolatedBySourceAndExplicitValuesWin() async throws {
        let policy = SourceNetworkPolicy()
        let url = URL(string: "https://same.example/path")!
        await policy.setCookieHeader("token=A; shared=stored", sourceID: "source-a", url: url)
        await policy.setCookieHeader("token=B", sourceID: "source-b", url: url)

        #expect(await policy.cookieHeader(sourceID: "source-a", url: url).contains("token=A"))
        #expect(await policy.cookieHeader(sourceID: "source-b", url: url) == "token=B")

        var source = BookSource(bookSourceUrl: "source-a", bookSourceName: "A")
        source.enabledCookieJar = true
        let prepared = try LegadoURLBuilder().prepare(#"https://same.example/path, {"headers":{"Cookie":"shared=explicit"}}"#)
        let transport = RecordingPolicyTransport(results: [.success(.init(data: Data(), statusCode: 200, headers: [:], finalURL: url))])
        _ = try await policy.execute(prepared, source: source, transport: transport, timeout: 1)
        let cookie = await transport.requests().first?.value(forHTTPHeaderField: "Cookie") ?? ""
        #expect(cookie.contains("token=A"))
        #expect(cookie.contains("shared=explicit"))
        #expect(!cookie.contains("shared=stored"))
    }

    @Test func retriesFailedHTTPResponsesConfiguredNumberAndHonorsDisabledCookieJar() async throws {
        let policy = SourceNetworkPolicy()
        let url = URL(string: "https://retry.example/data")!
        await policy.setCookieHeader("session=secret", sourceID: "source", url: url)
        var source = BookSource(bookSourceUrl: "source", bookSourceName: "源")
        source.enabledCookieJar = false
        let prepared = try LegadoURLBuilder().prepare(#"https://retry.example/data, {"retry":2}"#)
        let response = HTTPResponse(data: Data("ok".utf8), statusCode: 200, headers: [:], finalURL: url)
        let failed500 = HTTPResponse(data: Data(), statusCode: 500, headers: [:], finalURL: url)
        let failed502 = HTTPResponse(data: Data(), statusCode: 502, headers: [:], finalURL: url)
        let transport = RecordingPolicyTransport(results: [
            .failure(HTTPClientError.statusResponse(failed500)),
            .failure(HTTPClientError.statusResponse(failed502)),
            .success(response)
        ])

        let result = try await policy.execute(prepared, source: source, transport: transport, timeout: 1)

        #expect(String(decoding: result.data, as: UTF8.self) == "ok")
        #expect(await transport.requests().count == 3)
        #expect(await transport.requests().allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    @Test func doesNotRetryTransportFailures() async throws {
        let prepared = try LegadoURLBuilder().prepare(#"https://retry.example/data, {"retry":3}"#)
        let transport = RecordingPolicyTransport(results: [.failure(URLError(.timedOut))])

        await #expect(throws: URLError.self) {
            _ = try await SourceNetworkPolicy().execute(
                prepared,
                source: .init(bookSourceUrl: "retry", bookSourceName: "重试源"),
                transport: transport,
                timeout: 1
            )
        }

        #expect(await transport.requests().count == 1)
    }

    @Test func capturesCookiesWhileRetryingFailedHTTPResponse() async throws {
        let policy = SourceNetworkPolicy()
        let url = URL(string: "https://auth.example/data")!
        let failed = HTTPResponse(
            data: Data(),
            statusCode: 429,
            headers: ["Set-Cookie": "session=renewed; Path=/; Secure"],
            finalURL: url
        )
        let success = HTTPResponse(data: Data("ok".utf8), statusCode: 200, headers: [:], finalURL: url)
        let transport = RecordingPolicyTransport(results: [
            .failure(HTTPClientError.statusResponse(failed)),
            .success(success)
        ])
        let source = BookSource(bookSourceUrl: "auth-source", bookSourceName: "登录源")
        let prepared = try LegadoURLBuilder().prepare(#"https://auth.example/data, {"retry":1}"#)

        _ = try await policy.execute(prepared, source: source, transport: transport, timeout: 1)

        #expect(await policy.cookieHeader(sourceID: source.id, url: url).contains("session=renewed"))
        #expect(await transport.requests().count == 2)
    }

    @Test func decodesExplicitLegacyCharsetAndHeaderCharset() throws {
        let gb18030 = try #require(HTTPTextDecoder.encoding(named: "GB18030"))
        let chinese = "旧编码正文"
        let legacyData = try #require(chinese.data(using: gb18030))
        let url = try #require(URL(string: "https://encoding.example"))

        let explicit = HTTPResponse(data: legacyData, statusCode: 200, headers: [:], finalURL: url, requestedCharset: "gbk")
        let header = HTTPResponse(data: legacyData, statusCode: 200, headers: ["Content-Type": "text/html; charset=GB18030"], finalURL: url)

        #expect(explicit.decodedText == chinese)
        #expect(header.decodedText == chinese)
    }

    @Test func removesUnicodeBOMBeforeDecoding() throws {
        let url = try #require(URL(string: "https://encoding.example"))
        let text = "目录正文"
        var data = Data([0xFF, 0xFE])
        data.append(try #require(text.data(using: .utf16LittleEndian)))

        #expect(HTTPResponse(data: data, statusCode: 200, headers: [:], finalURL: url).decodedText == text)
    }

    @Test func appliesResponseBodyJavaScriptAndCarriesVariables() async throws {
        let url = try #require(URL(string: "https://script.example/content"))
        let prepared = try LegadoURLBuilder().prepare(
            #"https://script.example/content, {"bodyJs":"java.put('bodyChanged', 'yes'); result.replace('旧正文', '新正文')"}"#
        )
        let transport = RecordingPolicyTransport(results: [.success(.init(
            data: Data("旧正文".utf8),
            statusCode: 200,
            headers: [:],
            finalURL: url
        ))])

        let response = try await SourceNetworkPolicy().execute(
            prepared,
            source: .init(bookSourceUrl: "script", bookSourceName: "脚本源"),
            transport: transport,
            timeout: 1
        )

        #expect(response.decodedText == "新正文")
        #expect(response.requestVariables["bodyChanged"] == "yes")
    }

    @Test func routesWebViewRequestsThroughExecutorAndStillAppliesBodyJS() async throws {
        let url = try #require(URL(string: "https://web.example/rendered"))
        let prepared = try LegadoURLBuilder().prepare(
            #"https://web.example/page, {"webView":true,"webJs":"document.body.dataset.ready='1'","webViewDelayTime":250,"bodyJs":"result.replace('原始', '渲染')"}"#
        )
        let executor = await MainActor.run { RecordingWebViewExecutor(response: .init(
            data: Data("<html>原始正文</html>".utf8),
            statusCode: 200,
            headers: [:],
            finalURL: url
        )) }

        let response = try await SourceNetworkPolicy().execute(
            prepared,
            source: .init(bookSourceUrl: "web", bookSourceName: "网页源"),
            transport: RecordingPolicyTransport(results: []),
            timeout: 2,
            webViewExecutor: executor
        )

        #expect(response.decodedText == "<html>渲染正文</html>")
        #expect(await executor.callCount == 1)
        #expect(await executor.lastPrepared?.webJavaScript?.contains("dataset.ready") == true)
        #expect(await executor.lastPrepared?.webViewDelayMilliseconds == 250)
    }

    @Test func recordsRealPreparedRequestAndFinalResponseForDifferentialTesting() async throws {
        let url = try #require(URL(string: "https://snapshot.example/final"))
        let prepared = try LegadoURLBuilder().prepare(
            #"https://snapshot.example/search?q={{key}}, {"headers":{"Cookie":"session=secret","X-Test":"yes"},"retry":2}"#,
            context: .init(key: "测试")
        )
        let response = HTTPResponse(
            data: Data("正文".utf8),
            statusCode: 200,
            headers: ["Content-Type": "text/plain; charset=utf-8", "Set-Cookie": "token=private; Path=/"],
            finalURL: url
        )
        let recorder = MemoryDifferentialSnapshotRecorder(caseID: "html-001")

        _ = try await SourceNetworkPolicy().execute(
            prepared,
            source: .init(bookSourceUrl: "snapshot-source", bookSourceName: "快照源"),
            transport: RecordingPolicyTransport(results: [.success(response)]),
            timeout: 12,
            snapshotRecorder: recorder,
            snapshotStage: .search
        )

        let snapshots = await recorder.snapshots
        let snapshot = try #require(snapshots.first)
        #expect(snapshot.caseID == "html-001")
        #expect(snapshot.stage == .search)
        #expect(snapshot.request.ruleURL.contains("{{key}}"))
        #expect(snapshot.request.renderedURL.contains("%E6%B5%8B%E8%AF%95"))
        #expect(snapshot.request.headers["x-test"] == "yes")
        #expect(snapshot.request.headers["cookie"]?.contains("secret") == false)
        #expect(snapshot.response.finalURL == url.absoluteString)
        #expect(snapshot.response.bodySHA256.count == 64)
        #expect(snapshot.response.setCookies["token"]?.contains("private") == false)
    }

    @Test func emitsBusinessSnapshotFromContentReport() throws {
        let report = ChapterContentReport(
            title: "第一章",
            content: "正文",
            supplementalContent: "副正文",
            diagnostics: [],
            pagesVisited: 2
        )
        let snapshot = DifferentialBusinessSnapshot.content(caseID: "json-001", report: report)
        let object = try JSONSerialization.jsonObject(with: snapshot.encoded()) as? [String: Any]
        let result = object?["result"] as? [String: Any]
        let content = result?["content"] as? [String: Any]

        #expect(object?["platform"] as? String == "ios")
        #expect(object?["flow"] as? String == "content")
        #expect(content?["text"] as? String == "正文")
        #expect(content?["pagesVisited"] as? Int == 2)
    }

    @Test func typeOptionReturnsLowercaseHex() async throws {
        let url = try #require(URL(string: "https://binary.example/image"))
        let prepared = try LegadoURLBuilder().prepare(#"https://binary.example/image, {"type":"image"}"#)
        let transport = RecordingPolicyTransport(results: [.success(.init(
            data: Data([0x00, 0x7F, 0xA5, 0xFF]), statusCode: 200, headers: [:], finalURL: url
        ))])

        let response = try await SourceNetworkPolicy().execute(
            prepared,
            source: .init(bookSourceUrl: "binary", bookSourceName: "二进制源"),
            transport: transport,
            timeout: 1
        )

        #expect(response.decodedText == "007fa5ff")
    }

    @Test func readsBase64DataURIWithoutCallingNetworkTransport() async throws {
        let prepared = try LegadoURLBuilder().prepare(
            #"data:application/octet-stream;base64,AP+l, {"type":"image"}"#
        )
        let transport = RecordingPolicyTransport(results: [])

        let response = try await SourceNetworkPolicy().execute(
            prepared,
            source: .init(bookSourceUrl: "data-uri", bookSourceName: "内嵌数据源"),
            transport: transport,
            timeout: 1
        )

        #expect(response.decodedText == "00ffa5")
        #expect(response.headers["Content-Type"] == "application/octet-stream")
        #expect(await transport.requests().isEmpty)
    }

    @Test func sourceProxyHeaderIsRemovedAndRoutedThroughProxyTransport() async throws {
        let url = try #require(URL(string: "https://proxy.example/data"))
        let prepared = try LegadoURLBuilder().prepare(
            "https://proxy.example/data",
            defaultHeaders: ["proxy": "socks5://127.0.0.1:1080"]
        )
        let transport = ProxyRecordingPolicyTransport(response: .init(
            data: Data("ok".utf8), statusCode: 200, headers: [:], finalURL: url
        ))

        _ = try await SourceNetworkPolicy().execute(
            prepared,
            source: .init(bookSourceUrl: "proxy", bookSourceName: "代理源"),
            transport: transport,
            timeout: 1
        )

        #expect(await transport.proxy == "socks5://127.0.0.1:1080")
        #expect(await transport.request?.value(forHTTPHeaderField: "proxy") == nil)
    }

    @Test func recordsFinalHTTPFailureAndErrorBodyForDifferentialTesting() async throws {
        let url = try #require(URL(string: "https://failure.example/data"))
        let failed = HTTPResponse(
            data: Data("temporary unavailable".utf8),
            statusCode: 503,
            headers: ["Retry-After": "0"],
            finalURL: url
        )
        let recorder = MemoryDifferentialSnapshotRecorder(caseID: "html-002")
        let prepared = try LegadoURLBuilder().prepare("https://failure.example/data")

        await #expect(throws: HTTPClientError.self) {
            _ = try await SourceNetworkPolicy().execute(
                prepared,
                source: .init(bookSourceUrl: "failure", bookSourceName: "失败源"),
                transport: RecordingPolicyTransport(results: [.failure(HTTPClientError.statusResponse(failed))]),
                timeout: 1,
                snapshotRecorder: recorder,
                snapshotStage: .detail
            )
        }

        let snapshots = await recorder.snapshots
        let snapshot = try #require(snapshots.first)
        #expect(snapshot.response.statusCode == 503)
        #expect(snapshot.response.bodySHA256.count == 64)
        #expect(snapshot.response.error?.code == "http.503")
        #expect(snapshot.response.error?.legadoCode == -7)
    }

    @Test func httpTTSServiceTemplateAndImportPreserveTextAndProtocol() throws {
        do {
            var template = HttpTTSRequestTemplate()
            template.address = "https://tts.example.test/audio?voice={{voice}}"
            template.headers = #"{"Authorization":"Bearer {{token}}"}"#
            template.body = #"{"input":"{{text}}","speed":"{{speed}}","metadata":{"enabled":true}}"#
            template.variableNames = ["token"]
            let custom = try template.engine(id: 782343, name: "通用模板")
            #expect(custom.requestTemplate == template)
            let text = "引号\"与换行\n正文"
            BookSourceRuntimeStore.shared.put(sourceID: custom.sourceKey, key: "loginInfo", value: #"{"voice":"中文 voice","token":"fixture-secret"}"#)
            defer { BookSourceRuntimeStore.shared.put(sourceID: custom.sourceKey, key: "loginInfo", value: "") }
            let built = try LegadoURLBuilder().prepare(custom.url, context: .init(variables: ["speakText": text, "speakSpeed": "12"], source: custom.bookSourceAdapter))
            let body = try JSONSerialization.jsonObject(with: #require(built.body)) as! [String: Any]
            #expect(body["input"] as? String == text)
            #expect(body["speed"] as? Double == 1.2)
            #expect(built.headers["Authorization"] == "Bearer fixture-secret")
            #expect(!custom.url.contains("fixture-secret"))
            var advanced = custom
            advanced.url += "\n// customized"
            #expect(advanced.requestTemplate == nil)
        }
        let engine = try HttpTTS.openAICompatible(id: 987654, name: "Home", address: "http://192.168.31.251:20001/v1/")
        #expect(engine.openAIServiceAddress == "http://192.168.31.251:20001/v1/audio/speech")
        let domain = try HttpTTS.openAICompatible(id: 7, name: "服务", address: "tts.example.com")
        #expect(domain.openAIServiceAddress == "https://tts.example.com/v1/audio/speech")
        var customized = domain
        customized.url += "\n// 自定义规则"
        let updated = try customized.updatingOpenAIServiceAddress("other.example")
        #expect(updated.openAIServiceAddress == "https://other.example/v1/audio/speech")
        #expect(updated.url.hasSuffix("\n// 自定义规则"))
        #expect(updated.header == customized.header)
        let text = "“汾阴侯这么急着见朕”\n\"引号\"和\\斜线"
        let request = try LegadoURLBuilder().prepare(engine.url, context: .init(variables: ["speakText": text, "speakSpeed": "15"], source: engine.bookSourceAdapter))
        #expect(request.url.absoluteString == "http://192.168.31.251:20001/v1/audio/speech")
        let requestBody = try #require(request.body)
        let body = try #require(try JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
        #expect(body["input"] as? String == text)
        #expect(body["speed"] as? Double == 1.5)
        let data = try JSONEncoder().encode([engine, engine, HttpTTS(id: 987655, name: "参数调节说明", url: "")])
        let report = try HttpTTS.inspectImport(data)
        #expect(report.engines.count == 1)
        #expect(report.notes.map(\.name) == ["参数调节说明"])
        var link = URLComponents(string: "legado://import/httpTTS")!
        link.queryItems = [.init(name: "src", value: String(decoding: data, as: UTF8.self))]
        #expect(try RuleImportInput.parse(link.string!, kind: "httpTTS") == .json(String(decoding: data, as: UTF8.self)))
        #expect(throws: (any Error).self) { try HttpTTS.decodeImport(Data(#"{"bookSourceName":"书源","bookSourceUrl":"https://test"}"#.utf8)) }
        #expect(throws: (any Error).self) { try HttpTTS.openAICompatible(id: 1, name: "错误", address: "file:///etc/passwd") }
        if let path = ProcessInfo.processInfo.environment["LEGADO_LIVE_TTS_FIXTURE"] {
            let collection = try HttpTTS.inspectImport(Data(contentsOf: URL(fileURLWithPath: path)))
            #expect(collection.engines.count == 55)
            #expect(collection.notes.count == 1)
            for value in collection.engines {
                let request = try LegadoURLBuilder().prepare(value.url, context: .init(variables: ["speakText": text, "speakSpeed": "10"], source: value.bookSourceAdapter))
                #expect(!request.url.absoluteString.contains("{{"))
            }
            print("[Live TTS] 856adf0e: 55 request rules rendered; 1 documentation item preserved.")
        }
    }

    @Test func httpTTSLoadsChineseVoicesWithCredentialsAndRejectsUnauthorizedService() async throws {
        let url = try #require(URL(string: "https://tts.example/v1/voices?language=zh-CN"))
        let success = HTTPResponse(data: Data(#"{"voices":[{"name":"zh-CN-XiaoxiaoNeural","language":"zh-CN","gender":"Female"}]}"#.utf8), statusCode: 200, headers: [:], finalURL: url)
        let failure = HTTPResponse(data: Data(), statusCode: 401, headers: [:], finalURL: url)
        let transport = RecordingPolicyTransport(results: [.success(success), .success(failure)])
        let service = HttpTTSService(transport: transport)
        let voices = try await service.voices(address: "tts.example", apiKey: "test-key")
        #expect(voices.map(\.id) == ["zh-CN-XiaoxiaoNeural"])
        let request = try #require(await transport.requests().first)
        #expect(request.url == url)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        await #expect(throws: HTTPClientError.self) { _ = try await service.voices(address: "tts.example", apiKey: "wrong-key") }
    }

    @Test func httpTTSRendersSpeakVariablesAndReturnsBinaryAudio() async throws {
        let url = try #require(URL(string: "https://tts.example/audio"))
        let audio = Data([0x52, 0x49, 0x46, 0x46])
        let transport = RecordingPolicyTransport(results: [.success(.init(
            data: audio,
            statusCode: 200,
            headers: ["Content-Type": "audio/wav; charset=binary"],
            finalURL: url
        ))])
        var engine = HttpTTS(id: 9, name: "测试", url: #"https://tts.example/audio, {"method":"POST","body":"text={{speakText}}&speed={{speakSpeed}}"}"#)
        engine.contentType = #"audio/.*"#
        engine.header = #"{"X-Engine":"legado"}"#
        engine.loginCheckJs = #"if (result.headers().get('Content-Type').indexOf('audio/') !== 0) throw 'bad content'; result"#
        let cache = HttpTTSAudioCache(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))

        let service = HttpTTSService(
            networkPolicy: .init(),
            transport: transport,
            cache: cache
        )
        let result = try await service.audio(engine: engine, text: "第一段", speechRate: 7)
        let cached = try await service.audio(engine: engine, text: "第一段", speechRate: 7)

        #expect(result.data == audio)
        #expect(cached.data == audio)
        #expect(result.contentType == "audio/wav")
        let requests = await transport.requests()
        let request = try #require(requests.first)
        #expect(request.httpMethod == "POST")
        #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("speed=7"))
        #expect(request.value(forHTTPHeaderField: "X-Engine") == "legado")
        #expect(requests.count == 1)
    }

    @Test func httpTTSStreamsChunksAndStoresCompletedResponseInCache() async throws {
        let url = try #require(URL(string: "https://tts.example/stream"))
        let first = Data(repeating: 0x41, count: 4)
        let second = Data(repeating: 0x42, count: 3)
        let transport = RecordingStreamingTransport(url: url, chunks: [first, second], failures: [URLError(.networkConnectionLost)])
        var engine = HttpTTS(id: 12, name: "流式", url: url.absoluteString)
        engine.contentType = #"audio/.*"#
        let cache = HttpTTSAudioCache(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let service = HttpTTSService(networkPolicy: .init(), transport: transport, cache: cache)

        let streamed = try await service.audioStream(engine: engine, text: "第一段", speechRate: 10)
        #expect(streamed.isIncremental)
        #expect(streamed.expectedContentLength == 7)
        var received: [Data] = []
        for try await chunk in streamed.chunks { received.append(chunk) }
        #expect(received == [first, second])

        let cached = try await service.audioStream(engine: engine, text: "第一段", speechRate: 10)
        #expect(!cached.isIncremental)
        var cachedData = Data()
        for try await chunk in cached.chunks { cachedData.append(chunk) }
        #expect(cachedData == first + second)
        #expect(await transport.requestCount() == 2)
        #expect(!HttpTTSService.isRetryable(CancellationError()))
        #expect(!HttpTTSService.isRetryable(HTTPClientError.statusResponse(.init(data: Data(), statusCode: 401, headers: [:], finalURL: url))))
    }

    @Test func httpTTSCacheSeparatesEnginesAndInvalidatesEditedVoiceConfiguration() async throws {
        let url = try #require(URL(string: "https://tts.example/shared"))
        let transport = RecordingPolicyTransport(results: ["first", "second", "edited", "voice-changed"].map {
            .success(.init(data: Data($0.utf8), statusCode: 200, headers: ["Content-Type": "audio/mpeg"], finalURL: url))
        })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = HttpTTSService(networkPolicy: .init(), transport: transport, cache: .init(directory: directory))
        var engine = HttpTTS(id: 987321, name: "声音一", url: url.absoluteString)
        engine.header = #"{"X-Voice":"first"}"#
        let first = try await service.audio(engine: engine, text: "相同正文", speechRate: 5)
        engine.id = 987322
        let runtime = BookSourceRuntimeStore.shared
        runtime.put(sourceID: engine.sourceKey, key: "loginInfo", value: "")
        defer { runtime.put(sourceID: engine.sourceKey, key: "loginInfo", value: "") }
        let second = try await service.audio(engine: engine, text: "相同正文", speechRate: 5)
        engine.header = #"@js:JSON.stringify({"X-Voice":source.getLoginInfoMap().get("voice") || "edited"})"#
        let edited = try await service.audio(engine: engine, text: "相同正文", speechRate: 5)
        let cached = try await service.audio(engine: engine, text: "相同正文", speechRate: 5)
        #expect(first.data == Data("first".utf8))
        #expect(second.data == Data("second".utf8))
        #expect(edited.data == Data("edited".utf8))
        #expect(cached.data == edited.data)
        #expect(await transport.requests().count == 3)
        runtime.put(sourceID: engine.sourceKey, key: "loginInfo", value: #"{"voice":"another-voice"}"#)
        let changed = try await service.audio(engine: engine, text: "相同正文", speechRate: 5)
        #expect(changed.data == Data("voice-changed".utf8))
        #expect(await transport.requests().count == 4)
        #expect(await transport.requests().last?.value(forHTTPHeaderField: "X-Voice") == "another-voice")
    }

    @Test func httpTTSDecodesDefaultsWithMissingFieldsAndLoginUIArray() throws {
        let data = Data(#"{"id":-100,"name":"百度","url":"https://tts.example","loginUi":[{"name":"token","type":"text"}]}"#.utf8)
        let value = try JSONDecoder().decode(HttpTTS.self, from: data)
        #expect(value.id == -100)
        #expect(value.concurrentRate == nil)
        #expect(value.enabledCookieJar == false)
        #expect(value.loginUi?.contains("token") == true)
        #expect(value.lastUpdateTime > 0)
    }

    @Test func httpTTSRejectsTextErrorResponse() async throws {
        let url = try #require(URL(string: "https://tts.example/error"))
        let response = HTTPResponse(
            data: Data("额度不足".utf8),
            statusCode: 200,
            headers: ["Content-Type": "application/json"],
            finalURL: url
        )
        let transport = RecordingPolicyTransport(results: Array(repeating: .success(response), count: 6))
        let engine = HttpTTS(id: 10, name: "错误", url: url.absoluteString)
        let cache = HttpTTSAudioCache(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))

        await #expect(throws: HttpTTSServiceError.self) {
            _ = try await HttpTTSService(
                networkPolicy: .init(),
                transport: transport,
                cache: cache
            ).audio(engine: engine, text: "测试", speechRate: 5)
        }
        #expect(await transport.requests().count == 1)
        let errorBody = Data(#"{"err_no":502,"err_msg":"Error sk auth."}"#.utf8)
        let stream = RecordingStreamingTransport(url: url, chunks: [errorBody.prefix(12), errorBody.dropFirst(12)], contentType: "application/json")
        do {
            _ = try await HttpTTSService(networkPolicy: .init(), transport: stream, cache: cache)
                .audioStream(engine: engine, text: "流式错误", speechRate: 10)
            Issue.record("错误 JSON 不应作为音频播放")
        } catch {
            #expect(error.localizedDescription == "朗读服务鉴权失败，请更新声源或检查凭据（Error sk auth.）")
        }
        #expect(await stream.requestCount() == 1)
    }

    @Test func httpTTSRebuildsRequestWhenLoginCheckInitializesURL() async throws {
        let url = try #require(URL(string: "https://tts.example/recover"))
        let transport = RecordingPolicyTransport(results: [
            .success(.init(
                data: Data(#"{"status":40000001}"#.utf8),
                statusCode: 401,
                headers: ["Content-Type": "application/json"],
                finalURL: url
            )),
            .success(.init(
                data: Data([0x49, 0x44, 0x33]),
                statusCode: 200,
                headers: ["Content-Type": "audio/mpeg"],
                finalURL: url
            ))
        ])
        var engine = HttpTTS(id: 11, name: "恢复", url: url.absoluteString)
        engine.loginCheckJs = "java.initUrl(); java.getResponse()"
        engine.contentType = "audio/.*"
        let cache = HttpTTSAudioCache(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))

        let audio = try await HttpTTSService(
            networkPolicy: .init(),
            transport: transport,
            cache: cache
        ).audio(engine: engine, text: "测试", speechRate: 5)

        #expect(audio.contentType == "audio/mpeg")
        #expect(await transport.requests().count == 2)
    }
}

private actor RecordingPolicyTransport: HTTPTransport {
    private var results: [Result<HTTPResponse, any Error>]
    private var recorded: [URLRequest] = []

    init(results: [Result<HTTPResponse, any Error>]) { self.results = results }

    func data(for request: URLRequest) async throws -> HTTPResponse {
        recorded.append(request)
        guard !results.isEmpty else { throw URLError(.badServerResponse) }
        return try results.removeFirst().get()
    }

    func requests() -> [URLRequest] { recorded }
}

private actor RecordingStreamingTransport: StreamingHTTPTransport {
    let url: URL
    let values: [Data]
    let contentType: String
    private var count = 0
    private var failures: [URLError]

    init(url: URL, chunks: [Data], contentType: String = "audio/mpeg", failures: [URLError] = []) {
        self.url = url
        values = chunks
        self.contentType = contentType
        self.failures = failures
    }

    func data(for request: URLRequest) async throws -> HTTPResponse {
        count += 1
        return .init(
            data: values.reduce(into: Data()) { $0.append($1) },
            statusCode: 200,
            headers: ["Content-Type": contentType],
            finalURL: url
        )
    }

    func stream(for request: URLRequest) async throws -> HTTPStreamResponse {
        count += 1
        if !failures.isEmpty { throw failures.removeFirst() }
        let chunks = values
        return .init(
            statusCode: 200,
            headers: ["Content-Type": contentType],
            finalURL: url,
            expectedContentLength: Int64(chunks.reduce(0) { $0 + $1.count }),
            chunks: AsyncThrowingStream { continuation in
                for chunk in chunks { continuation.yield(chunk) }
                continuation.finish()
            }
        )
    }

    func requestCount() -> Int { count }
}

private actor ProxyRecordingPolicyTransport: ProxyHTTPTransport {
    let response: HTTPResponse
    private(set) var proxy: String?
    private(set) var request: URLRequest?

    init(response: HTTPResponse) { self.response = response }

    func data(for request: URLRequest) async throws -> HTTPResponse { response }

    func data(for request: URLRequest, proxy: String) async throws -> HTTPResponse {
        self.request = request
        self.proxy = proxy
        return response
    }
}

@MainActor
private final class RecordingWebViewExecutor: SourceWebViewRequestExecuting, @unchecked Sendable {
    let response: HTTPResponse
    private(set) var callCount = 0
    private(set) var lastPrepared: PreparedRequest?

    init(response: HTTPResponse) { self.response = response }

    func execute(_ prepared: PreparedRequest, source: BookSource, timeout: TimeInterval) async throws -> HTTPResponse {
        callCount += 1
        lastPrepared = prepared
        return response
    }
}
