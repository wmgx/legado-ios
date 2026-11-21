import SwiftUI
import UniformTypeIdentifiers
import UIKit
@preconcurrency import AVFoundation

struct HttpTTSImportRequest: Identifiable {
    let id = UUID()
    let input: String
}

private struct HttpTTSRequestDraft: Identifiable {
    let id = UUID()
    let seed: HttpTTS?
}

struct HttpTTSManagementView: View {
    @Environment(\.dismiss) private var dismiss
    var sampleText = "选好声音和语速后，就可以开始听书了。"
    @StateObject private var model = HttpTTSLibraryModel()
    @StateObject private var preview = ReaderSpeechController()
    @State private var previewID: Int64?
    @State private var editing: HttpTTS?
    @State private var loggingIn: HttpTTS?
    @State private var importRequest: HttpTTSImportRequest?
    @State private var importsFile = false
    @State private var showsScanner = false
    @State private var requestDraft: HttpTTSRequestDraft?
    @State private var exportsFile = false
    @State private var search = ""
    @State private var isSelecting = false
    @State private var selectedIDs = Set<Int64>()
    @State private var deletingIDs = Set<Int64>()
    @State private var confirmsDelete = false
    @State private var testTask: Task<Void, Never>?
    @State private var isTesting = false
    @State private var testResults: [Int64: String] = [:]
    @State private var exportDocument = ConfigurationJSONDocument(data: Data("[]".utf8))
    @AppStorage("appTtsEngine") private var defaultEngine = ""

    private var visibleEngines: [HttpTTS] {
        let values = model.engines.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        return values.filter { String($0.id) == defaultEngine } + values.filter { String($0.id) != defaultEngine }
    }

    var body: some View {
        List {
            Section {
                if model.loadError != nil {
                    ReadingLoadError(title: "朗读引擎加载失败") { Task { await model.load() } }
                }
                ForEach(visibleEngines) { engine in engineRow(engine) }
                    .onDelete { offsets in confirmDeletion(Set(offsets.map { visibleEngines[$0].id })) }
            } footer: {
                Text("\(model.engines.count) 个声音配置")
            }
        }
        .readingListTopMargin(8)
        .overlay { if model.isLoading { ProgressView("正在加载引擎…") } }
        .navigationTitle(isSelecting ? "已选 \(selectedIDs.count) 项" : "朗读服务")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .readingTabBarHidden()
        .readingSearchable(text: $search, prompt: "搜索声音或服务")
        .readingScrollDismissesKeyboard()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if isSelecting { Button("取消") { testTask?.cancel(); isSelecting = false; selectedIDs = [] } }
                else { Button { dismiss() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("返回") }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isSelecting {
                    Menu("选择") {
                        Button("全选当前列表") { selectedIDs.formUnion(visibleEngines.map(\.id)) }
                        Button("取消全选") { selectedIDs = [] }
                        Button("仅选择失败项") { selectedIDs = Set(testResults.filter { $0.value.hasPrefix("失败") }.keys) }
                    }.disabled(isTesting)
                } else {
                    Menu("添加服务", systemImage: "plus") {
                        Button("自定义朗读服务", systemImage: "curlybraces.square") { requestDraft = .init(seed: nil) }
                        Button("扫码添加", systemImage: "qrcode.viewfinder") { showsScanner = true }
                        Button("链接或 JSON", systemImage: "link") { importRequest = .init(input: "") }
                        Button("从文件导入", systemImage: "doc") { importsFile = true }
                        Divider()
                        Button("恢复内置引擎", systemImage: "arrow.counterclockwise") { Task { await model.restoreDefaults() } }
                        Button("手动编辑规则", systemImage: "curlybraces") { editing = HttpTTS() }
                    }
                    .accessibilityLabel("添加服务")
                    .accessibilityIdentifier("speech.addService")
                    Menu("更多", systemImage: "ellipsis.circle") {
                        Button("批量管理", systemImage: "checklist") { preview.stop(); isSelecting = true }.disabled(model.engines.isEmpty)
                        Button("导出全部引擎", systemImage: "square.and.arrow.up") { exportEngines(model.engines) }
                        Button("清除朗读缓存", systemImage: "trash") { Task { await HttpTTSAudioCache.shared.clear() } }
                    }
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("speech.more")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                HStack {
                    Button(isTesting ? "停止测试" : "测试") { if isTesting { testTask?.cancel() } else { startTests() } }
                        .disabled(selectedIDs.isEmpty)
                    Spacer()
                    Button("导出") { exportEngines(model.engines.filter { selectedIDs.contains($0.id) }) }.disabled(selectedIDs.isEmpty || isTesting)
                    Spacer()
                    Button("删除", role: .destructive) { confirmDeletion(selectedIDs) }.disabled(selectedIDs.isEmpty || isTesting)
                }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 24).frame(minHeight: 54)
                .background(.ultraThinMaterial)
            }
        }
        .alert("删除朗读引擎？", isPresented: $confirmsDelete) {
            Button("取消", role: .cancel) {}
            Button("删除 \(deletingIDs.count) 个引擎", role: .destructive) {
                let ids = deletingIDs
                Task {
                    if ids.contains(previewID ?? 0) { preview.stop() }
                    if await model.delete(at: IndexSet(model.engines.indices.filter { ids.contains(model.engines[$0].id) })) {
                        selectedIDs.subtract(ids)
                        if ids.contains(where: { String($0) == defaultEngine }) { defaultEngine = "" }
                    }
                }
            }
        } message: { Text("将删除 \(deletingIDs.count) 个引擎配置。若包含默认朗读声音，默认朗读将恢复为系统声音。") }
        .task { await model.load() }
        .onDisappear { preview.stop(); testTask?.cancel() }
        .fullScreenCover(item: $editing) { engine in
            ReadingNavigationStack { HttpTTSEditorView(engine: engine) { value in await model.save(value) } }
        }
        .fullScreenCover(item: $loggingIn) { engine in
            ReadingNavigationStack { httpTTSConfiguration(engine, library: model, sampleText: sampleText) }
        }
        .sheet(item: $importRequest) { request in HttpTTSImportView(input: request.input, library: model) }
        .sheet(isPresented: $showsScanner) {
            QRCodeImportView(subject: "朗读引擎") { importRequest = .init(input: $0) }
        }
        .fullScreenCover(item: $requestDraft) { draft in
            ReadingNavigationStack { HttpTTSRequestEditor(library: model, copying: draft.seed, sampleText: sampleText) }
        }
        .fileImporter(isPresented: $importsFile, allowedContentTypes: [.json, .data]) { result in
            do {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                guard let input = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                importRequest = .init(input: input)
            } catch { model.errorMessage = error.localizedDescription }
        }
        .fileExporter(isPresented: $exportsFile, document: exportDocument, contentType: .json, defaultFilename: "httpTTS") { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        .onChange(of: model.errorMessage) { error in
            guard let error, editing == nil, loggingIn == nil, importRequest == nil, requestDraft == nil else { return }
            Toast.reportFailure("朗读引擎操作失败", category: "朗读引擎", subject: "朗读服务", reason: error)
            model.errorMessage = nil
        }
    }

    @ViewBuilder
    private func engineRow(_ engine: HttpTTS) -> some View {
        if isSelecting {
            Button {
                if !selectedIDs.insert(engine.id).inserted { selectedIDs.remove(engine.id) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedIDs.contains(engine.id) ? "checkmark.circle.fill" : "circle").font(.title3)
                    engineTitle(engine)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(isTesting).accessibilityIdentifier("speech.select.\(engine.id)")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Button { loggingIn = engine } label: {
                        engineTitle(engine).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("打开声音与服务配置")
                    .accessibilityIdentifier("speech.configure.\(engine.id)")
                    .contextMenu { engineActions(engine) }
                    Button {
                        if previewID == engine.id, preview.isPreviewActive {
                            preview.stop()
                            return
                        }
                        if previewID != engine.id { preview.stop() }
                        previewID = engine.id
                        preview.configure(followsSystemRate: true, speechRate: 5, readByPage: false)
                        preview.toggleHTTP(engine: engine, text: sampleText)
                    } label: {
                        Image(systemName: previewID == engine.id && preview.isPreviewActive ? "stop.circle" : "play.circle")
                            .font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel(previewID == engine.id && preview.isPreviewActive ? "停止试听" : "试听")
                        .accessibilityIdentifier("speech.preview.\(engine.id)")
                    Menu { engineActions(engine) } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                        .accessibilityLabel("管理 \(engine.name)")
                        .accessibilityIdentifier("speech.manage.\(engine.id)")
                }
                if previewID == engine.id {
                    if preview.isBuffering { ProgressView() }
                    else if preview.isSpeaking { Text("正在朗读").font(.caption).accessibilityIdentifier("speech.enginePlayback") }
                    if let error = preview.errorMessage {
                        Text(error).font(.caption).foregroundStyle(.red).accessibilityIdentifier("speech.engineError")
                    }
                }
            }.buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func engineActions(_ engine: HttpTTS) -> some View {
        Button("配置声音与服务") { loggingIn = engine }
        if engine.openAIServiceAddress != nil {
            Button("复制为请求模板") { requestDraft = .init(seed: engine) }
        }
        Button("高级规则") { editing = engine }
        Button("设为默认朗读声音") { defaultEngine = String(engine.id) }.disabled(defaultEngine == String(engine.id))
        Button("导出此引擎") { exportEngines([engine]) }
        Button("删除", role: .destructive) { confirmDeletion([engine.id]) }
    }

    private func engineTitle(_ engine: HttpTTS) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(engine.name).font(.body).lineLimit(1).truncationMode(.tail).foregroundStyle(.primary)
                let address = engine.openAIServiceAddress ?? engine.url
                let endpoint = address.range(of: #"https?://[^/\s"',{}<>]+"#, options: .regularExpression)
                Text(endpoint.flatMap { URLComponents(string: String(address[$0]))?.host } ?? "#\(engine.id)")
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let result = testResults[engine.id] {
                    Text(result).font(.caption).foregroundStyle(result.hasPrefix("失败") ? Color.red : Color.secondary)
                        .lineLimit(2).accessibilityIdentifier("speech.testResult.\(engine.id)")
                }
            }
            Spacer(minLength: 0)
            if defaultEngine == String(engine.id) {
                Text("默认").font(.subheadline).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
    }

    private func confirmDeletion(_ ids: Set<Int64>) { deletingIDs = ids; confirmsDelete = true }

    private func exportEngines(_ engines: [HttpTTS]) {
        do {
            exportDocument = .init(data: try JSONEncoder().encode(engines))
            exportsFile = true
        } catch { model.errorMessage = error.localizedDescription }
    }

    private func startTests() {
        preview.stop()
        let values = model.engines.filter { selectedIDs.contains($0.id) }
        let text = String(sampleText.prefix(100))
        isTesting = true
        testTask = Task { @MainActor in
            defer { isTesting = false; testTask = nil }
            for engine in values {
                guard !Task.isCancelled else { break }
                testResults[engine.id] = "正在检测…"
                do { try await Self.probe(engine, text: text); testResults[engine.id] = "音频可播放" }
                catch {
                    if Task.isCancelled { testResults[engine.id] = "已取消"; break }
                    testResults[engine.id] = "失败：" + error.localizedDescription
                }
            }
        }
    }

    nonisolated private static func probe(_ engine: HttpTTS, text: String) async throws {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                let audio = try await HttpTTSService().audio(engine: engine, text: text, speechRate: 10)
                _ = try AVAudioPlayer(data: audio.data)
                return true
            }
            group.addTask { try await Task.sleep(nanoseconds: 12_000_000_000); throw URLError(.timedOut) }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }
}

struct HttpTTSImportView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: HttpTTSLibraryModel
    @State private var input: String
    @State private var engines: [HttpTTS] = []
    @State private var notes: [HttpTTS] = []
    @State private var selected = Set<Int64>()
    @State private var working = false
    @State private var error: String?
    @State private var imported = false
    @State private var usesAsDefault = true

    init(input: String, library: HttpTTSLibraryModel) {
        _input = State(initialValue: input)
        self.library = library
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                if imported {
                    Section {
                        Label("已导入 \(selected.count) 个引擎", systemImage: "checkmark.circle.fill")
                        ForEach(engines.filter { selected.contains($0.id) }) { engine in
                            if engine.loginUi?.isEmpty == false {
                                NavigationLink("配置参数 · \(engine.name)") { httpTTSConfiguration(engine, library: library) }
                            }
                        }
                        Text("已保存配置，可用性尚未检测。请先试听；书籍选择“使用默认声音”即可使用默认朗读声音。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if engines.isEmpty {
                    Section {
                        Button("从剪贴板粘贴", systemImage: "doc.on.clipboard") { input = UIPasteboard.general.string ?? "" }
                        TextEditor(text: $input).frame(minHeight: 180)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .accessibilityIdentifier("speech.importInput")
                        Button("读取并预览") { Task { await preview() } }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                    } header: { Text("引擎链接或 JSON") }
                    footer: { Text("粘贴分享链接或配置文本，读取后选择要导入的项。") }
                } else {
                    Section {
                        ForEach(engines) { engine in
                            Toggle(isOn: Binding(get: { selected.contains(engine.id) }, set: { if $0 { selected.insert(engine.id) } else { selected.remove(engine.id) } })) {
                                VStack(alignment: .leading) {
                                    Text(engine.name)
                                    Text(importState(engine)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: { Text("选择引擎（\(selected.count)/\(engines.count)）").accessibilityIdentifier("speech.importCount") }
                    if !notes.isEmpty {
                        Section("说明与不完整记录（\(notes.count) 条，不导入）") {
                            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                                Text(note.name.isEmpty ? "缺少名称或请求地址" : note.name)
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section {
                        if selected.count == 1 { Toggle("设为默认朗读声音", isOn: $usesAsDefault) }
                        Text("相同 ID 的引擎将被替换。导入不会执行引擎脚本，开始试听或朗读时才会运行。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("重新输入") { engines = []; notes = []; selected = [] }
                    }
                }
                if working { ProgressView("正在处理…") }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(imported ? "导入完成" : "导入朗读引擎")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(imported ? "完成" : "取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if !imported, !engines.isEmpty {
                        Button("导入") { Task {
                            working = true
                            let values = engines.filter { selected.contains($0.id) }
                            let makeDefault = usesAsDefault && values.count == 1 ? values.first?.id : nil
                            if await library.importEngines(values, defaultEngine: makeDefault) {
                                Toast.show("已导入 \(values.count) 个朗读引擎")
                                if values.contains(where: { $0.loginUi?.isEmpty == false }) {
                                    imported = true
                                } else {
                                    dismiss()
                                }
                            } else { error = library.errorMessage }
                            working = false
                        } }.disabled(selected.isEmpty || working)
                    }
                }
            }
            .task { await library.load(); if !input.isEmpty { await preview() } }
        }
    }

    private func importState(_ engine: HttpTTS) -> String {
        guard let old = library.engines.first(where: { $0.id == engine.id }) else { return "新增" }
        return engine.lastUpdateTime > old.lastUpdateTime ? "更新 · 将替换已有引擎" : "已有 · 选择后覆盖"
    }

    private func preview() async {
        working = true; error = nil
        defer { working = false }
        do {
            let result = try await library.previewImport(input)
            engines = result.engines
            notes = result.notes
            selected = Set(engines.filter { engine in
                !library.engines.contains { $0.id == engine.id && $0.lastUpdateTime >= engine.lastUpdateTime }
            }.map(\.id))
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor @ViewBuilder
private func httpTTSConfiguration(_ engine: HttpTTS, library: HttpTTSLibraryModel, sampleText: String = "你好，欢迎开始听书。") -> some View {
    if engine.requestTemplate != nil {
        HttpTTSRequestEditor(library: library, engine: engine, sampleText: sampleText)
    } else if engine.openAIServiceAddress != nil {
        HttpTTSServiceSetupView(library: library, engine: engine, sampleText: sampleText)
    } else if engine.loginUi?.isEmpty == false {
        HttpTTSLoginView(engine: engine, library: library)
    } else {
        HttpTTSEditorView(engine: engine) { value in await library.save(value) }
    }
}
