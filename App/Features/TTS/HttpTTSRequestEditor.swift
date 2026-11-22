import SwiftUI
import UniformTypeIdentifiers
import UIKit
@preconcurrency import AVFoundation

private struct HttpTTSLoginRow: Decodable, Identifiable {
    var name = ""
    var type = "text"
    var action: String?
    var chars: [String?]?
    var `default`: String?
    var viewName: String?
    var id: String { "\(name)-\(type)" }

    private enum CodingKeys: String, CodingKey { case name, type, action, chars, `default`, viewName }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try values.decodeIfPresent(String.self, forKey: .type) ?? "text"
        action = try values.decodeIfPresent(String.self, forKey: .action)
        chars = try values.decodeIfPresent([String?].self, forKey: .chars)
        `default` = try values.decodeIfPresent(String.self, forKey: .default)
        viewName = try values.decodeIfPresent(String.self, forKey: .viewName)
    }
}

struct HttpTTSLoginView: View {
    @Environment(\.dismiss) private var dismiss
    let engine: HttpTTS
    @ObservedObject var library: HttpTTSLibraryModel
    @State private var initialValues: [String: String] = [:]
    @State private var showsDiscard = false
    @State private var rows: [HttpTTSLoginRow] = []
    @State private var values: [String: String] = [:]
    @State private var errorMessage: String?
    @State private var isRunning = false
    @State private var pendingFieldAction: Task<Void, Never>?

    var body: some View {
        Form {
            if rows.isEmpty, errorMessage == nil {
                ProgressView("正在生成登录表单…")
            }
            ForEach(rows) { row in
                switch row.type {
                case "password":
                    SecureField(label(for: row), text: binding(for: row))
                        .onChange(of: values[row.name]) { _ in scheduleFieldAction(row.action) }
                case "select":
                    Picker(label(for: row), selection: binding(for: row)) {
                        ForEach(options(for: row), id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: values[row.name]) { _ in runAction(row.action) }
                case "toggle":
                    Picker(label(for: row), selection: binding(for: row)) {
                        ForEach(options(for: row), id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: values[row.name]) { _ in runAction(row.action) }
                case "button":
                    Button(label(for: row)) { runAction(row.action) }
                default:
                    TextField(label(for: row), text: binding(for: row))
                        .onChange(of: values[row.name]) { _ in scheduleFieldAction(row.action) }
                }
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).font(.footnote) }
            Section {
                NavigationLink("高级规则") {
                    HttpTTSEditorView(engine: engine) { value in
                        guard await library.save(value) else { return false }
                        dismiss()
                        return true
                    }
                }.disabled(values != initialValues || isRunning)
            } footer: { Text(values != initialValues ? "请先保存参数，再编辑高级规则。" : "修改服务参数会影响使用此引擎的书籍。") }
        }
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled(values != initialValues || isRunning)
        .alert("放弃未保存的修改？", isPresented: $showsDiscard) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .navigationTitle("服务参数 · \(engine.name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { if values != initialValues { showsDiscard = true } else { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isRunning ? "执行中…" : (engine.loginUrl?.isEmpty == false ? "登录" : "保存参数")) { saveAndLogin() }.disabled(isRunning)
            }
        }
        .task { loadRows(); initialValues = values }
        .onDisappear { pendingFieldAction?.cancel() }
    }

    private func loadRows() {
        do {
            values = decodeLoginInfo()
            let json = try renderedLoginUI()
            rows = try JSONDecoder().decode([HttpTTSLoginRow].self, from: Data(json.utf8))
            for row in rows where row.type != "button" && values[row.name] == nil {
                values[row.name] = row.default ?? options(for: row).first ?? ""
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func renderedLoginUI() throws -> String {
        guard var raw = engine.loginUi?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "[]"
        }
        let script: String?
        if raw.hasPrefix("@js:") {
            script = String(raw.dropFirst(4))
        } else if raw.hasPrefix("<js>"), raw.hasSuffix("</js>") {
            script = String(raw.dropFirst(4).dropLast(5))
        } else {
            script = nil
        }
        if let script {
            let result = try JavaScriptRuleEvaluator().evaluate(
                script: script,
                result: .object(values.mapValues(JSONValue.string)),
                executionContext: .init(source: engine.bookSourceAdapter)
            )
            raw = result.value.stringValue
        }
        return raw
    }

    private func decodeLoginInfo() -> [String: String] {
        let raw = BookSourceRuntimeStore.shared.get(sourceID: engine.sourceKey, key: "loginInfo")
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.mapValues { String(describing: $0) }
    }

    private func binding(for row: HttpTTSLoginRow) -> Binding<String> {
        Binding(get: { values[row.name] ?? row.default ?? "" }, set: { values[row.name] = $0 })
    }

    private func options(for row: HttpTTSLoginRow) -> [String] {
        let options = row.chars?.compactMap { $0 } ?? []
        return options.isEmpty ? [row.default ?? ""] : options
    }

    private func label(for row: HttpTTSLoginRow) -> String {
        guard let value = row.viewName, value.count >= 2,
              value.first == "'", value.last == "'" else { return row.name }
        return String(value.dropFirst().dropLast())
    }

    private func runAction(_ action: String?) {
        guard let action, !action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isRunning = true
        errorMessage = nil
        let engine = engine
        let values = values
        Task { @MainActor in
            defer { isRunning = false }
            do {
                _ = try await Task.detached {
                    try JavaScriptRuleEvaluator().evaluate(
                        script: "\(engine.loginUrl ?? "")\n\(action)",
                        result: .object(values.mapValues(JSONValue.string)),
                        executionContext: .init(source: engine.bookSourceAdapter)
                    )
                }.value
                if engine.loginUi?.hasPrefix("@js:") == true { loadRows() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func scheduleFieldAction(_ action: String?) {
        guard action?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return }
        pendingFieldAction?.cancel()
        pendingFieldAction = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
                runAction(action)
            } catch { }
        }
    }

    private func saveAndLogin() {
        isRunning = true
        errorMessage = nil
        do {
            let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            let raw = String(decoding: data, as: UTF8.self)
            BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: raw)
            let engine = engine
            let values = values
            Task { @MainActor in
                do {
                    if let login = engine.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !login.isEmpty {
                        _ = try await Task.detached {
                            try JavaScriptRuleEvaluator().evaluate(
                                script: "\(login)\nif (typeof login === 'function') login.apply(this);",
                                result: .object(values.mapValues(JSONValue.string)),
                                executionContext: .init(source: engine.bookSourceAdapter)
                            )
                        }.value
                    }
                    VoiceProbeHistory.shared.remove([engine.id])
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                    isRunning = false
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            isRunning = false
        }
    }
}

struct ConfigurationJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct HttpTTSRequestEditor: View {
    private struct Variable: Identifiable {
        let id = UUID()
        var name: String
        var value: String
    }
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: HttpTTSLibraryModel
    @StateObject private var preview = ReaderSpeechController()
    private let original: HttpTTS?
    // 用 @State 固定：SwiftUI 重建结构体时 let 会重新取时间，导致试听密钥写入和清理用的 ID 不一致。
    @State private var draftID: Int64
    @State private var previewID = -Int64(Date().timeIntervalSince1970 * 1_000)
    private let initialName: String
    private let initialTemplate: HttpTTSRequestTemplate
    private let initialParameters: [String: String]
    @State private var name: String
    @State private var template: HttpTTSRequestTemplate
    @State private var voice: String
    @State private var variables: [Variable]
    @State private var text: String
    @State private var usesAsDefault = false
    @State private var saving = false
    @State private var error: String?
    @State private var discardsChanges = false
    @AppStorage("appTtsEngine") private var defaultEngine = ""
    @AppStorage("ttsFollowSys") private var followsRate = true
    @AppStorage("ttsSpeechRate") private var rate = 5
    @AppStorage("streamReadAloudAudio") private var streamsAudio = true

    init(library: HttpTTSLibraryModel, engine: HttpTTS? = nil, copying: HttpTTS? = nil, sampleText: String) {
        self.library = library
        original = engine
        _draftID = State(initialValue: engine?.id ?? Int64(Date().timeIntervalSince1970 * 1_000))
        let source = engine ?? copying
        let raw = source.map { BookSourceRuntimeStore.shared.get(sourceID: $0.sourceKey, key: "loginInfo") } ?? "{}"
        var values = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] ?? [:]
        var configuration = engine?.requestTemplate ?? HttpTTSRequestTemplate()
        if let address = copying?.openAIServiceAddress {
            configuration.address = address
            configuration.headers = #"{"Authorization":"Bearer {{token}}"}"#
            configuration.body = #"{"model":"tts-1","input":"{{text}}","voice":"{{voice}}","speed":"{{speed}}","response_format":"mp3"}"#
            configuration.variableNames = ["token"]
            values["token"] = values["apiKey"] ?? ""
        }
        let title = engine?.name ?? copying.map { $0.name + " · 请求模板" } ?? "自定义朗读服务"
        let parameters = Dictionary(uniqueKeysWithValues: (["voice"] + configuration.variableNames).map { ($0, values[$0] ?? "") })
        initialName = title; initialTemplate = configuration; initialParameters = parameters
        _name = State(initialValue: title); _template = State(initialValue: configuration)
        _voice = State(initialValue: parameters["voice"] ?? "")
        _variables = State(initialValue: configuration.variableNames.map { .init(name: $0, value: parameters[$0] ?? "") })
        _text = State(initialValue: sampleText)
    }

    private var parameters: [String: String] {
        var result = ["voice": voice]
        for variable in variables { result[variable.name.trimmingCharacters(in: .whitespacesAndNewlines)] = variable.value }
        return result
    }
    private var currentTemplate: HttpTTSRequestTemplate {
        var value = template
        value.variableNames = variables.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        return value
    }
    private var isDirty: Bool { name != initialName || currentTemplate != initialTemplate || parameters != initialParameters || usesAsDefault }

    var body: some View {
        requestForm
        .navigationTitle("服务请求").navigationBarTitleDisplayMode(.inline).navigationBarBackButtonHidden(true)
        .readingScrollDismissesKeyboard()
        .toolbar { requestToolbar }
        .interactiveDismissDisabled(isDirty || saving)
        .alert("放弃未保存的修改？", isPresented: $discardsChanges) {
            Button("放弃修改", role: .destructive) { dismiss() }; Button("继续编辑", role: .cancel) {}
        }
        .onDisappear { preview.stop(); BookSourceRuntimeStore.shared.put(sourceID: "httpTts:\(previewID)", key: "loginInfo", value: "") }
    }

    private var requestForm: some View {
        Form {
            Section("请求") {
                Button("填入 OpenAI Speech 预设（可选）") {
                    template.method = "POST"; template.jsonBody = true
                    template.headers = #"{"Authorization":"Bearer {{token}}"}"#
                    template.body = #"{"model":"tts-1","input":"{{text}}","voice":"{{voice}}","speed":"{{speed}}","response_format":"mp3"}"#
                    template.contentType = "audio/mpeg"
                    if voice.isEmpty { voice = "alloy" }
                    if !variables.contains(where: { $0.name == "token" }) { variables.append(.init(name: "token", value: "")) }
                }
                TextField("名称", text: $name)
                TextField("完整请求地址", text: $template.address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .accessibilityIdentifier("speech.templateAddress")
                Picker("请求方式", selection: $template.method) { Text("POST").tag("POST"); Text("GET").tag("GET") }
            }
            Section {
                TextEditor(text: $template.headers).font(.body.monospaced()).frame(minHeight: 90)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("请求头 JSON")
            } header: { Text("请求头") } footer: { Text("按服务文档填写 JSON，不预设鉴权方式。用 {{变量名}} 引用变量；密钥填变量值，不写入模板。") }
            if template.method == "POST" {
                Section {
                    Picker("请求体格式", selection: $template.jsonBody) { Text("JSON").tag(true); Text("文本").tag(false) }.pickerStyle(.segmented)
                    TextEditor(text: $template.body).font(.body.monospaced()).frame(minHeight: 160)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("请求体模板")
                } header: { Text("请求体") } footer: { Text("JSON 中的 {{text}} 会正确处理引号与换行；文本中的 {{text|url}} 可用于表单编码。") }
            }
            Section {
                TextField("音色 ID（可留空）", text: $voice).textInputAutocapitalization(.never).autocorrectionDisabled()
                ForEach($variables) { $variable in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("变量名，例如 token", text: $variable.name).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("删除变量", systemImage: "minus.circle", role: .destructive) { variables.removeAll { $0.id == variable.id } }.labelStyle(.iconOnly)
                        }
                        SecureField("变量值", text: $variable.value).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }.padding(.vertical, 4)
                }
                Button("添加变量", systemImage: "plus") { variables.append(.init(name: "", value: "")) }
            } header: { Text("变量") } footer: { Text("内置 {{text}} 正文、{{voice}} 音色、{{speed}} 倍速（1 表示正常速度）。自定义变量通过 {{变量名}} 引用；值单独保存在应用配置内，不随模板导出。") }
            Section {
                TextField("响应音频类型（可留空）", text: $template.contentType).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("响应") } footer: { Text("服务需直接返回可解码的音频。JSON 音频地址、鉴权脚本或特殊响应请使用高级规则。") }
            Section {
                ReadingTextField("试听正文", text: $text, axis: .vertical).lineLimit(5)
                    .accessibilityIdentifier("speech.templateText")
                Button(preview.isSpeaking || preview.isBuffering ? "停止试听" : "试听请求", systemImage: preview.isSpeaking || preview.isBuffering ? "stop.fill" : "play.fill") { play() }
                    .disabled(saving).accessibilityIdentifier("speech.templatePreview")
                if preview.isBuffering { ProgressView("正在获取音频…") }
                else if preview.isSpeaking { Text("正在试听").accessibilityIdentifier("speech.templatePlaying") }
                else if preview.completionCount > 0, preview.errorMessage == nil { Text("试听完成").accessibilityIdentifier("speech.templatePlayed") }
                if let message = error ?? preview.errorMessage { Text(message).font(.footnote).foregroundStyle(.red) }
            } header: { Text("保存前试听") } footer: { Text("试听不会保存配置，也不会修改默认朗读声音。") }
            Section {
                if original.map({ String($0.id) == defaultEngine }) == true { Label("已是默认朗读声音", systemImage: "checkmark.circle") }
                else { Toggle("设为默认朗读声音", isOn: $usesAsDefault) }
            }
            if let original {
                Section {
                    NavigationLink("高级规则") {
                        HttpTTSEditorView(engine: original) { value in
                            guard await library.save(value) else { return false }
                            dismiss(); return true
                        }
                    }.disabled(isDirty)
                } footer: { Text("先保存普通表单的修改，再编辑高级规则；自定义过的脚本保留在高级编辑器中。") }
            }
        }
    }

    @ToolbarContentBuilder
    private var requestToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("取消") { if isDirty { discardsChanges = true } else { dismiss() } }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(saving ? "保存中…" : "保存") { save() }.disabled(saving || template.address.isEmpty)
        }
    }

    private func configuredEngine(id: Int64) throws -> HttpTTS {
        let generated = try currentTemplate.engine(id: id, name: name)
        var result = original ?? generated
        result.id = id; result.name = generated.name; result.url = generated.url
        result.loginUi = generated.loginUi; result.contentType = generated.contentType
        return result
    }
    private func loginInfo() throws -> String { String(decoding: try JSONEncoder().encode(parameters), as: UTF8.self) }
    private func play() {
        if preview.isSpeaking || preview.isBuffering { preview.stop(); return }
        do {
            let engine = try configuredEngine(id: previewID)
            BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: try loginInfo())
            error = nil
            preview.configure(followsSystemRate: followsRate, speechRate: rate, readByPage: false, streamsHTTPAudio: streamsAudio)
            preview.toggleHTTP(engine: engine, text: text)
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        do {
            let engine = try configuredEngine(id: draftID)
            let values = try loginInfo()
            saving = true; preview.stop(); error = nil
            Task {
                if await library.save(engine) {
                    BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: values)
                    if usesAsDefault { defaultEngine = String(engine.id) }
                    dismiss()
                } else { error = library.errorMessage ?? "保存失败，请重试" }
                saving = false
            }
        } catch { self.error = error.localizedDescription }
    }
}


extension ReaderSpeechController {
    var isPreviewActive: Bool { isBuffering || isSpeaking || isPaused }
}
