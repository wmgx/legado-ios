import SwiftUI
import UniformTypeIdentifiers
import UIKit
@preconcurrency import AVFoundation

struct HttpTTSServiceSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: HttpTTSLibraryModel
    let original: HttpTTS?
    private let initialValues: [String]
    @State private var showsDiscard = false
    @State private var name: String
    @State private var address: String
    @State private var apiKey: String
    @State private var voiceChoice: String
    @State private var customVoice: String
    @State private var testText: String
    @State private var voices: [HttpTTSVoice] = []
    @State private var voiceNote: String?
    @State private var voiceTask: Task<Void, Never>?
    @State private var loadingVoices = false
    @State private var hasTested = false
    @State private var error: String?
    @State private var saving = false
    @State private var usesAsDefault = true
    @State private var newID = Int64(Date().timeIntervalSince1970 * 1000)
    @StateObject private var preview = ReaderSpeechController()
    @AppStorage("appTtsEngine") private var defaultEngine = ""

    private var voice: String { voiceChoice == "custom" ? customVoice.trimmingCharacters(in: .whitespacesAndNewlines) : voiceChoice }
    private var voiceIDs: [String] { voices.isEmpty ? [voice].filter { !$0.isEmpty } : voices.map(\.id) }
    private var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !voice.isEmpty }
    private var previewID: Int64 { -newID }

    init(library: HttpTTSLibraryModel, engine: HttpTTS? = nil, sampleText: String = "你好，欢迎开始听书。") {
        self.library = library
        original = engine
        let raw = engine.map { BookSourceRuntimeStore.shared.get(sourceID: $0.sourceKey, key: "loginInfo") } ?? "{}"
        let values = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] ?? [:]
        let voice = values["voice"] ?? "zh-CN-YunxiNeural"
        _name = State(initialValue: engine?.name ?? "自定义朗读服务")
        _address = State(initialValue: engine?.openAIServiceAddress ?? "")
        _apiKey = State(initialValue: values["apiKey"] ?? "")
        _voiceChoice = State(initialValue: HttpTTSVoice.knownChineseLabels[voice] == nil ? "custom" : voice)
        _customVoice = State(initialValue: HttpTTSVoice.knownChineseLabels[voice] == nil ? voice : "")
        _testText = State(initialValue: String(sampleText.prefix(160)))
        _usesAsDefault = State(initialValue: engine == nil)
        _voices = State(initialValue: Self.cachedVoices(for: engine?.openAIServiceAddress ?? ""))
        initialValues = [engine?.name ?? "自定义朗读服务", engine?.openAIServiceAddress ?? "", values["apiKey"] ?? "", voice, String(engine == nil)]
    }

    private var isDirty: Bool { [name, address, apiKey, voice, String(usesAsDefault)] != initialValues }

    // 声音列表很少变化，按服务地址缓存上次成功的结果；服务偶发卡顿时仍可直接选择声音。
    private static func voiceCacheKey(_ address: String) -> String {
        "ttsVoiceCache." + address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    static func cachedVoices(for address: String) -> [HttpTTSVoice] {
        guard !address.isEmpty, let data = UserDefaults.standard.data(forKey: voiceCacheKey(address)) else { return [] }
        return (try? JSONDecoder().decode([HttpTTSVoice].self, from: data)) ?? []
    }
    static func storeVoices(_ voices: [HttpTTSVoice], for address: String) {
        guard !voices.isEmpty, let data = try? JSONEncoder().encode(voices) else { return }
        UserDefaults.standard.set(data, forKey: voiceCacheKey(address))
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("名称")
                    TextField("给服务起个名字", text: $name).multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("speech.serviceName")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("服务地址")
                    HStack {
                        TextField("tts.example.com", text: $address)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .accessibilityIdentifier("speech.serviceAddress")
                        if !address.isEmpty {
                            Button { address = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 32, height: 44)
                            }.buttonStyle(.borderless).accessibilityLabel("清空服务地址")
                        }
                    }
                }
                HStack {
                    Text("密钥")
                    SecureField("无需鉴权可留空", text: $apiKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().multilineTextAlignment(.trailing)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("speech.serviceKey")
                    if !apiKey.isEmpty { Text("已填写").font(.caption).foregroundStyle(.secondary) }
                }
                Button { loadVoices() } label: {
                    HStack {
                        Text("获取声音列表")
                        Spacer()
                        if loadingVoices { ProgressView() }
                    }
                }.disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loadingVoices || saving)
                    .accessibilityIdentifier("speech.serviceConnect")
                if !voices.isEmpty {
                    Label("已连接 · \(voices.count) 个中文声音", systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("speech.serviceConnection")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("speech.serviceError") }
            } header: { Text("服务") } footer: { Text("部分服务不提供声音列表。") }
            Section {
                Picker("声音", selection: $voiceChoice) {
                    ForEach(voiceIDs, id: \.self) { id in Text(HttpTTSVoice.knownChineseLabels[id] ?? id).tag(id) }
                    if voiceChoice != "custom", !voiceIDs.contains(voiceChoice) { Text(HttpTTSVoice.knownChineseLabels[voiceChoice] ?? voiceChoice).tag(voiceChoice) }
                    Text("其他音色…").tag("custom")
                }.accessibilityIdentifier("speech.serviceVoice")
                if voiceChoice == "custom" {
                    TextField("服务提供的音色 ID", text: $customVoice)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("speech.serviceCustomVoice")
                }
            } header: { Text("声音") } footer: { if let voiceNote { Text(voiceNote) } }
            Section("试听") {
                ReadingTextField("试听文本", text: $testText, axis: .vertical)
                    .lineLimit(3)
                    .accessibilityIdentifier("speech.serviceText")
                Button { playPreview() } label: {
                    Label(preview.isPreviewActive ? "停止试听" : "试听当前声音",
                          systemImage: preview.isPreviewActive ? "stop.fill" : "play.fill")
                }.disabled(!preview.isPreviewActive &&
                           (!valid || testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loadingVoices || saving))
                    .accessibilityIdentifier("speech.servicePreview")
                if hasTested {
                    if preview.isBuffering { ProgressView() }
                    else if preview.isSpeaking {
                        Label("连接成功，正在试听", systemImage: "checkmark.circle")
                            .font(.footnote).accessibilityIdentifier("speech.servicePlayback")
                    } else if preview.completionCount > 0, preview.errorMessage == nil {
                        Label("试听完成", systemImage: "checkmark.circle").font(.footnote)
                    }
                    if let message = preview.errorMessage { Text(message).font(.footnote).foregroundStyle(.red) }
                }
            }
            Section {
                if let original, defaultEngine == String(original.id) { Label("已是默认朗读声音", systemImage: "checkmark.circle") }
                else { Toggle("设为默认朗读声音", isOn: $usesAsDefault) }
            }
            if original != nil {
                Section {
                    if let original {
                        NavigationLink("高级规则") {
                            HttpTTSEditorView(engine: original) { value in
                                guard await library.save(value) else { return false }
                                dismiss()
                                return true
                            }
                        }.disabled(isDirty)
                    }
                } footer: { Text(isDirty ? "请先保存服务配置，再编辑高级规则。" : "请求脚本与解析规则，仅在需要调整接口时编辑。") }
            }
        }
        .interactiveDismissDisabled(isDirty || saving)
        .alert("放弃未保存的修改？", isPresented: $showsDiscard) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .readingScrollDismissesKeyboard()
        .navigationTitle(original == nil ? "连接自定义朗读服务" : "声音与连接").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { if isDirty { showsDiscard = true } else { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { Button(saving ? "保存中…" : "保存") { save() }.disabled(!valid || saving || loadingVoices) }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("收起键盘") { dismissKeyboard() }
            }
        }
        .onChange(of: [address, apiKey]) { _ in
            voiceTask?.cancel(); loadingVoices = false; voices = Self.cachedVoices(for: address); voiceNote = nil; resetPreview()
        }
        .onChange(of: [name, voice, testText]) { _ in resetPreview() }
        .onDisappear { voiceTask?.cancel(); resetPreview() }
    }

    private func resetPreview() {
        if hasTested {
            preview.stop()
            BookSourceRuntimeStore.shared.put(sourceID: "httpTts:\(previewID)", key: "loginInfo", value: "")
        }
        hasTested = false; error = nil
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func makeEngine(id: Int64) throws -> HttpTTS {
        let generated = try HttpTTS.openAICompatible(id: id, name: name, address: address)
        var engine = try original?.updatingOpenAIServiceAddress(address) ?? generated
        engine.id = id; engine.name = generated.name
        engine.lastUpdateTime = Int64(Date().timeIntervalSince1970 * 1000)
        return engine
    }

    private func loginInfo() throws -> String {
        let raw = original.map { BookSourceRuntimeStore.shared.get(sourceID: $0.sourceKey, key: "loginInfo") } ?? "{}"
        var values = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        values["apiKey"] = apiKey.trimmingCharacters(in: .whitespacesAndNewlines); values["voice"] = voice
        return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
    }

    private func playPreview() {
        if preview.isPreviewActive { preview.stop(); return }
        dismissKeyboard()
        do {
            error = nil
            let engine = try makeEngine(id: previewID)
            BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: try loginInfo())
            preview.configure(followsSystemRate: true, speechRate: 5, readByPage: false)
            hasTested = true
            preview.speakHTTP(engine: engine, text: testText)
        } catch { self.error = error.localizedDescription }
    }

    private func loadVoices() {
        dismissKeyboard()
        resetPreview(); voiceNote = nil; loadingVoices = true
        let address = address, key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        voiceTask = Task { @MainActor in
            defer { if !Task.isCancelled { loadingVoices = false; voiceTask = nil } }
            do {
                let result = try await HttpTTSService().voices(address: address, apiKey: key)
                guard !Task.isCancelled else { return }
                voices = result
                Self.storeVoices(result, for: address)
                if result.isEmpty { voiceNote = "没有返回声音列表，可直接填写服务提供的音色 ID。" }
                else if original == nil, !result.contains(where: { $0.id == voice }) { voiceChoice = result[0].id }
            } catch {
                guard !Task.isCancelled else { return }
                if case HTTPClientError.statusResponse(let response) = error {
                    if response.statusCode == 404 || response.statusCode == 405 {
                        voiceNote = "服务未提供声音列表，可直接填写服务提供的音色 ID。"
                    } else if response.statusCode == 401 || response.statusCode == 403 {
                        self.error = "连接被拒绝，请检查密钥或服务访问权限。"
                    } else { self.error = error.localizedDescription }
                } else if (error as? URLError)?.code == .timedOut {
                    voiceNote = voices.isEmpty ? "服务响应超时，可稍后重试，或直接填写音色 ID。" : "服务响应超时，已显示上次获取的声音列表。"
                } else { self.error = error.localizedDescription }
            }
        }
    }

    private func save() {
        dismissKeyboard()
        resetPreview(); saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let engine = try makeEngine(id: original?.id ?? newID)
                let info = try loginInfo()
                guard await library.importEngines([engine]) else { error = library.errorMessage; return }
                BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: info)
                if usesAsDefault { defaultEngine = String(engine.id) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct HttpTTSEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var engine: HttpTTS
    let onSave: (HttpTTS) async -> Bool
    private let original: HttpTTS
    private let initialLoginInfo: String
    @State private var showsDiscard = false
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var previewID = -Int64(Date().timeIntervalSince1970 * 1000)
    @StateObject private var speech = ReaderSpeechController()
    @State private var testText = "这是一段在线朗读引擎测试文本。"
    @State private var loginInfo: String
    @AppStorage("ttsFollowSys") private var followsRate = true
    @AppStorage("ttsSpeechRate") private var rate = 5
    @AppStorage("streamReadAloudAudio") private var streamsAudio = true

    init(engine: HttpTTS, onSave: @escaping (HttpTTS) async -> Bool) {
        original = engine
        initialLoginInfo = BookSourceRuntimeStore.shared.get(sourceID: engine.sourceKey, key: "loginInfo")
        _engine = State(initialValue: engine)
        self.onSave = onSave
        _loginInfo = State(initialValue: initialLoginInfo)
    }

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("名称", text: $engine.name)
                fieldLabel("请求地址")
                TextEditor(text: $engine.url).font(.body.monospaced()).frame(minHeight: 90)
                    .accessibilityLabel("请求地址")
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                ReadingInlineError(saveError)
            }
            Section("试听") {
                TextField("试听文本", text: $testText)
                Button(speech.isPreviewActive ? "停止试听" : "试听此引擎", systemImage: speech.isPreviewActive ? "stop.fill" : "play.fill") {
                    if speech.isPreviewActive { speech.stop(); return }
                    var previewEngine = engine
                    previewEngine.id = previewID
                    BookSourceRuntimeStore.shared.put(sourceID: previewEngine.sourceKey, key: "loginInfo", value: loginInfo)
                    speech.configure(followsSystemRate: followsRate, speechRate: rate, readByPage: false, streamsHTTPAudio: streamsAudio)
                    speech.toggleHTTP(engine: previewEngine, text: testText)
                }
                .disabled(!speech.isPreviewActive &&
                          (engine.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                if speech.isBuffering { ProgressView("正在准备音频…") }
                if let error = speech.errorMessage { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            Section {
                DisclosureGroup("高级配置") {
                    TextField("音频类型正则（可选）", text: optional(\.contentType))
                    TextField("并发率（可选）", text: optional(\.concurrentRate))
                    Toggle("启用 Cookie", isOn: optionalBool(\.enabledCookieJar))
                    fieldLabel("Header")
                    TextEditor(text: optional(\.header)).frame(minHeight: 80).accessibilityLabel("Header")
                    fieldLabel("JS 库")
                    TextEditor(text: optional(\.jsLib)).frame(minHeight: 100).accessibilityLabel("JS 库")
                    fieldLabel("登录地址/脚本")
                    TextEditor(text: optional(\.loginUrl)).frame(minHeight: 80).accessibilityLabel("登录地址/脚本")
                    fieldLabel("登录 UI")
                    TextEditor(text: optional(\.loginUi)).frame(minHeight: 80).accessibilityLabel("登录 UI")
                    fieldLabel("登录信息 JSON")
                    TextEditor(text: $loginInfo).frame(minHeight: 80).accessibilityLabel("登录信息 JSON")
                    fieldLabel("登录检查 JS")
                    TextEditor(text: optional(\.loginCheckJs)).frame(minHeight: 100).accessibilityLabel("登录检查 JS")
                }
            } footer: { Text("已有引擎通常只需填写服务参数。请求头和脚本仅在调试或自定义朗读服务时修改。") }
        }
        .accessibilityIdentifier("speech.engineForm")
        .readingScrollDismissesKeyboard()
        .navigationTitle(engine.name.isEmpty ? "新建在线朗读引擎" : "高级规则 · " + engine.name)
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled(engine != original || loginInfo != initialLoginInfo || isSaving)
        .alert("放弃未保存的修改？", isPresented: $showsDiscard) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { if engine != original || loginInfo != initialLoginInfo { showsDiscard = true } else { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    isSaving = true
                    Task { @MainActor in
                        defer { isSaving = false }
                        guard await onSave(engine) else { saveError = "未能保存引擎，请重试。"; return }
                        BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: loginInfo)
                        dismiss()
                    }
                }
                    .disabled(engine.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || engine.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .disabled(isSaving)
        .onDisappear {
            speech.stop()
            BookSourceRuntimeStore.shared.put(sourceID: "httpTts:\(previewID)", key: "loginInfo", value: "")
        }
    }

    private func fieldLabel(_ value: String) -> some View {
        Text(value).font(.subheadline.weight(.medium))
    }

    private func optional(_ keyPath: WritableKeyPath<HttpTTS, String?>) -> Binding<String> {
        Binding(get: { engine[keyPath: keyPath] ?? "" }, set: { engine[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }

    private func optionalBool(_ keyPath: WritableKeyPath<HttpTTS, Bool?>) -> Binding<Bool> {
        Binding(get: { engine[keyPath: keyPath] == true }, set: { engine[keyPath: keyPath] = $0 })
    }
}
