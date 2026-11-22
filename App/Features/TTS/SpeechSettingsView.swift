import SwiftUI
import UniformTypeIdentifiers
import UIKit
@preconcurrency import AVFoundation

struct BookSpeechVoice: Equatable {
    var engine: String?
    var voice: String?
}

struct SpeechSettingsView: View {
    @AppStorage("speechSkipsClutter") private var skipsClutter = true
    private let clutterFooter = "跳过分隔线、网址和章末求票等作者附言，正文显示不变。"
    private let playbackFooter = "按页朗读时，跨页的句子会分两页朗读；边加载边朗读只对在线声音有效，可缩短起播等待。"
    var bookName: String? = nil
    var bookVoice: Binding<BookSpeechVoice>? = nil
    var sampleText = "你好，欢迎开始听书。"
    var chapterPreviewText = ""
    var readerBack: (() -> Void)? = nil
    var onDefaultVoiceChanged: () -> Void = {}
    private enum ReaderDestination: String, Identifiable {
        case bookVoice, defaultVoice, services
        var id: String { rawValue }
    }

    @State private var readerDestination: ReaderDestination?
    @StateObject private var model = HttpTTSLibraryModel()
    @StateObject private var preview = ReaderSpeechController()
    @State private var testText = ""
    @State private var defaultVoiceRevision = 0
    @AppStorage("appTtsEngine") private var defaultEngine = ""
    @AppStorage("systemTtsVoice") private var voice = ""
    @AppStorage("ttsFollowSys") private var followsRate = true
    @AppStorage("ttsSpeechRate") private var rate = 5
    @AppStorage("readAloudByPage") private var byPage = false
    @AppStorage("streamReadAloudAudio") private var streamsAudio = true
    @AppStorage("readAloudWakeLock") private var keepsScreenOn = false
    @AppStorage("ignoreAudioFocus") private var mixesAudio = false
    @AppStorage("pauseReadAloudWhilePhoneCalls") private var pausesForCalls = false

    private var engineID: String {
        bookVoice?.wrappedValue.engine ?? defaultEngine
    }
    private var engine: HttpTTS? { model.engines.first { String($0.id) == engineID } }

    var body: some View {
        Group {
            if let readerBack { readerSettings(back: readerBack) }
            else { appSettings }
        }
        .fullScreenCover(item: $readerDestination) { destination in
            ReadingNavigationStack {
                if destination == .services {
                    HttpTTSManagementView(sampleText: testText)
                } else {
                    voiceSelection(destination == .bookVoice ? bookVoice : nil)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("返回", systemImage: "chevron.left") { readerDestination = nil }
                            }
                        }
                }
            }
        }
        .task { if testText.isEmpty { testText = sampleText }; await model.load() }
        .onDisappear { preview.stop() }
        .onChange(of: defaultEngine) { _ in preview.stop() }
        .onChange(of: bookVoice?.wrappedValue) { _ in preview.stop() }
        .onChange(of: voice) { _ in preview.stop() }
        .onChange(of: rate) { _ in preview.stop() }
        .onChange(of: followsRate) { _ in preview.stop() }
    }

    private var appSettings: some View {
        Form {
            Section("声音") {
                if let bookVoice { voiceLink("本书声音", bookVoice: bookVoice) }
                voiceLink("默认声音")
                NavigationLink("管理朗读服务") { HttpTTSManagementView(sampleText: testText) }
            }
            Section {
                Toggle("使用默认语速", isOn: $followsRate)
                HStack {
                    Text("朗读速度")
                    Spacer()
                    Text(String(format: "%.1f×", followsRate ? 1.0 : Double(rate + 5) / 10)).monospacedDigit()
                        .accessibilityIdentifier("speech.rateValue")
                }
                Slider(value: Binding(get: { Double(rate) }, set: { rate = Int($0); followsRate = false }), in: 0...45, step: 1)
                    .accessibilityLabel("朗读速度").accessibilityIdentifier("speech.rate")
                HStack {
                    ForEach([0, 5, 10, 15], id: \.self) { value in
                        Button(String(format: "%.1f×", Double(value + 5) / 10)) { rate = value; followsRate = false }
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background((!followsRate && rate == value ? Color.accentColor : .secondary).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                }.buttonStyle(.borderless)
            } header: { Text("语速") } footer: { Text("所有书籍共用，修改后立即生效。") }
            Section("试听") {
                TextField("试听文本", text: $testText)
                    .accessibilityIdentifier("speech.previewText")
                Button(action: playPreview) {
                    HStack {
                        Label(preview.isPreviewActive ? "停止试听" : "试听当前声音", systemImage: preview.isPreviewActive ? "stop.fill" : "play.fill")
                        Spacer()
                        if preview.isBuffering { ProgressView() }
                    }
                }
                .disabled(!preview.isPreviewActive &&
                          (testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (!engineID.isEmpty && engine == nil)))
                .accessibilityIdentifier("speech.preview")
                if model.isLoading { ProgressView("正在加载引擎…") }
                else if !engineID.isEmpty && engine == nil { Text("所选引擎已移除，请重新选择。").font(.footnote).foregroundStyle(.red) }
                if let error = preview.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                ReadingInlineError(model.errorMessage)
                if model.loadError != nil {
                    ReadingLoadError(title: "朗读引擎加载失败") { Task { await model.load() } }
                }
            }
            Section {
                NavigationLink("更多播放设置") {
                    Form {
                        Section {
                            Toggle("按页朗读", isOn: $byPage)
                            Toggle("边加载边朗读", isOn: $streamsAudio)
                            Toggle("朗读时保持亮屏", isOn: $keepsScreenOn)
                        } footer: { Text(playbackFooter) }
                        Section {
                            Toggle("朗读时跳过杂项", isOn: $skipsClutter)
                        } footer: { Text(clutterFooter).lineLimit(1).minimumScaleFactor(0.75) }
                        Section {
                            Toggle("与其他音频同时播放", isOn: $mixesAudio)
                            if mixesAudio { Toggle("来电时暂停", isOn: $pausesForCalls) }
                        }
                    }.navigationTitle("播放设置")
                }
            }
        }
        .navigationTitle("朗读设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func readerSettings(back: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            ReaderSettingsHeader(title: "朗读设置", back: back) {
                followsRate = true; rate = 5; byPage = false; streamsAudio = true
                skipsClutter = true; keepsScreenOn = false; mixesAudio = false; pausesForCalls = false
            }
            .padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ReaderSettingsGroup(title: "声音") {
                        if let bookVoice { voiceLink("本书声音", bookVoice: bookVoice) }
                        voiceLink("默认声音")
                        Button { readerDestination = .services } label: {
                            ReaderSettingsNavigationLabel(title: "管理朗读服务")
                                .readerSettingsRow().contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ReaderSettingsGroup(title: "语速", footer: "语速适用于所有书籍，修改后立即生效。") {
                        Toggle("使用默认语速", isOn: $followsRate).readerSettingsRow()
                        ReadingSliderRow(preview: ReadingSliderPreview(id: "speech.rate", title: "朗读速度",
                            value: Binding(get: { followsRate ? 5 : Double(rate) }, set: { rate = Int($0); followsRate = false }),
                            range: 0...45, step: 1, format: { String(format: "%.1f×", ($0 + 5) / 10) }).withCapsule())
                            .readerSettingsRow()
                        ReaderSettingsChoice(title: "常用语速", selection: Binding(
                            get: { followsRate ? 5 : rate }, set: { rate = $0; followsRate = false }),
                            options: [0, 5, 10, 15].map { ($0, String(format: "%.1f×", Double($0 + 5) / 10)) })
                    }
                    ReaderSettingsGroup(title: "试听") {
                        TextField("试听文本", text: $testText).accessibilityIdentifier("speech.previewText").readerSettingsRow()
                        Button(action: playPreview) {
                            HStack {
                                Label(preview.isPreviewActive ? "停止试听" : "试听当前声音",
                                      systemImage: preview.isPreviewActive ? "stop.fill" : "play.fill")
                                Spacer()
                                if preview.isBuffering { ProgressView() }
                            }
                            .readerSettingsRow().contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!preview.isPreviewActive && (testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                              || (!engineID.isEmpty && engine == nil)))
                        .accessibilityIdentifier("speech.preview")
                        if model.isLoading { ProgressView().readerSettingsRow() }
                        if model.loadError != nil {
                            Button("重新加载引擎") { Task { await model.load() } }.readerSettingsRow()
                        }
                    }
                    ReaderSettingsGroup(title: "播放设置", footer: playbackFooter, footerLineLimit: nil) {
                        Toggle("按页朗读", isOn: $byPage).readerSettingsRow()
                        Toggle("边加载边朗读", isOn: $streamsAudio).readerSettingsRow()
                        Toggle("朗读时保持亮屏", isOn: $keepsScreenOn).readerSettingsRow()
                        Toggle("与其他音频同时播放", isOn: $mixesAudio).readerSettingsRow()
                        if mixesAudio { Toggle("来电时暂停", isOn: $pausesForCalls).readerSettingsRow() }
                    }
                    ReaderSettingsGroup(title: "跳过内容", footer: clutterFooter) {
                        Toggle("朗读时跳过杂项", isOn: $skipsClutter).readerSettingsRow()
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .accessibilityIdentifier("reader.speechSettings.scroll")
        }
        .toggleStyle(SwitchToggleStyle(tint: .accentColor))
        .onChange(of: preview.errorMessage) { message in
            if let message {
                Toast.reportFailure("朗读试听失败", category: "朗读设置", subject: "试听", reason: message)
            }
        }
        .onChange(of: model.loadError) { message in
            if let message {
                Toast.reportFailure("朗读引擎加载失败", category: "朗读设置", subject: "加载引擎", reason: message)
            }
        }
    }

    private func voiceSelection(_ bookVoice: Binding<BookSpeechVoice>?) -> some View {
        SpeechVoiceSelectionView(model: model, defaultEngine: $defaultEngine, systemVoice: $voice,
            bookVoice: bookVoice, sampleText: testText.isEmpty
                ? (chapterPreviewText.isEmpty ? sampleText : chapterPreviewText) : testText,
            onDefaultVoiceChanged: {
                defaultVoiceRevision &+= 1
                onDefaultVoiceChanged()
            })
    }

    @ViewBuilder
    private func voiceLink(_ title: String, bookVoice: Binding<BookSpeechVoice>? = nil) -> some View {
        let value = speechVoiceName(bookVoice == nil ? defaultEngine : bookVoice?.wrappedValue.engine ?? "__global__",
            voice: bookVoice?.wrappedValue.engine == "" ? bookVoice?.wrappedValue.voice ?? voice : voice,
            engines: model.engines, onlineVoice: bookVoice?.wrappedValue.voice,
            defaultEngine: defaultEngine, includesService: bookVoice == nil)
        if readerBack != nil {
            Button { readerDestination = bookVoice == nil ? .defaultVoice : .bookVoice } label: {
                ReaderSettingsNavigationLabel(title: title, value: value)
                    .readerSettingsRow().contentShape(Rectangle()).id(defaultVoiceRevision)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                voiceSelection(bookVoice)
            } label: {
                SpeechVoiceValueRow(title: title, value: value).id(defaultVoiceRevision)
            }
        }
    }

    private func playPreview() {
        if preview.isPreviewActive { preview.stop(); return }
        preview.configure(followsSystemRate: followsRate, speechRate: rate, readByPage: false,
                          streamsHTTPAudio: streamsAudio, voiceIdentifier: bookVoice?.wrappedValue.voice ?? voice, ignoresAudioFocus: mixesAudio,
                          pausesForPhoneCalls: pausesForCalls, bookName: bookName ?? "试听")
        if let engine { preview.speakHTTP(engine: engine.usingVoice(bookVoice?.wrappedValue.voice), text: testText) }
        else { preview.speak(testText) }
    }
}

@MainActor
private func speechVoiceName(_ id: String, voice: String, engines: [HttpTTS], onlineVoice: String? = nil,
                             defaultEngine: String, includesService: Bool = false) -> String {
    let engineID = id == "__global__" ? defaultEngine : id
    let name: String
    if engineID.isEmpty {
        let system = AVSpeechSynthesisVoice(identifier: voice)
        name = system.map { includesService ? "\($0.name) · \($0.language)" : $0.name } ?? "默认中文声音"
    } else if let engine = engines.first(where: { String($0.id) == engineID }) {
        let selected = (id == "__global__" ? nil : onlineVoice) ?? savedSpeechVoice(engine)
        let voices = engine.openAIServiceAddress.map { HttpTTSServiceSetupView.cachedVoices(for: $0) }
        if includesService {
            name = engine.voiceDisplayName(voice: selected, voices: voices)
        } else {
            let match = voices?.first { $0.id == selected }
            name = match.map { $0.localizedName ?? $0.name }
                ?? (engine.openAIServiceAddress == nil ? engine.voiceServiceDisplayName : selected)
        }
    } else {
        name = "引擎已移除"
    }
    return id == "__global__" ? "默认（\(name)）" : name
}

private func speechLoginValues(_ engine: HttpTTS) -> [String: Any] {
    let raw = BookSourceRuntimeStore.shared.get(sourceID: engine.sourceKey, key: "loginInfo")
    return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
}

func savedSpeechVoice(_ engine: HttpTTS) -> String {
    (speechLoginValues(engine)["voice"] as? String) ?? "zh-CN-YunxiNeural"
}

private struct SpeechVoiceValueRow: View {
    let title: String
    let value: String
    @State private var width: CGFloat?

    var body: some View {
        HStack {
            Text(title).font(.body).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: width.map { $0 * 0.6 }, alignment: .trailing)
        }.background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { width = geometry.size.width }
                    .onChange(of: geometry.size.width) { width = $0 }
            }
        }.accessibilityElement(children: .combine)
    }
}

private struct SpeechVoiceSelectionView: View {
    @ObservedObject var model: HttpTTSLibraryModel
    @Binding var defaultEngine: String
    @Binding var systemVoice: String
    let bookVoice: Binding<BookSpeechVoice>?
    let sampleText: String
    let onDefaultVoiceChanged: () -> Void

    @StateObject private var preview = ReaderSpeechController()
    @State private var lists: [Int64: [HttpTTSVoice]] = [:]
    @State private var selectedPreview: UUID?
    @State private var saveError: String?

    private var followsDefault: Bool { bookVoice != nil && bookVoice?.wrappedValue.engine == nil }
    private var effectiveEngineID: String { bookVoice?.wrappedValue.engine ?? defaultEngine }
    private var effectiveEngine: HttpTTS? { model.engines.first { String($0.id) == effectiveEngineID } }
    private var sortedServices: [HttpTTS] {
        model.engines.sorted {
            if String($0.id) == effectiveEngineID { return $1.id != $0.id }
            if String($1.id) == effectiveEngineID { return false }
            return $0.voiceServiceDisplayName.localizedStandardCompare($1.voiceServiceDisplayName) == .orderedAscending
        }
    }

    var body: some View {
        List {
            Section { voiceCard }
            if let bookVoice {
                Section {
                    Button {
                        stopPreview()
                        bookVoice.wrappedValue = .init(engine: nil, voice: nil)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("使用默认声音").foregroundStyle(.primary)
                                Text("\(defaultVoiceName) · \(defaultServiceName)")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if followsDefault {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(followsDefault ? .isSelected : [])
                    .accessibilityIdentifier("speech.useDefaultVoice")
                }
            }
            ForEach(sortedServices) { engine in
                Section {
                    let voices = voices(for: engine)
                    if voices.isEmpty {
                        voiceRow("默认", engine: String(engine.id), voice: nil, id: "speech.choose.\(engine.id)")
                    } else {
                        let current = selectedVoice(for: engine)
                        if String(engine.id) == effectiveEngineID, !voices.contains(where: { $0.id == current }) {
                            voiceRow(current, engine: String(engine.id), voice: current, id: "speech.voice.\(current)")
                        }
                        ForEach(voices) { voice in
                            voiceRow(voice.localizedName ?? voice.name, engine: String(engine.id),
                                     voice: voice.id, id: "speech.voice.\(voice.id)")
                        }
                    }
                } header: { Text(engine.voiceServiceDisplayName).textCase(nil) }
            }
            Section {
                voiceRow("默认中文声音", engine: "", voice: nil, id: "speech.choose.system")
            } header: { Text("系统声音").textCase(nil) }
            Section {
                NavigationLink("管理朗读服务") {
                    HttpTTSManagementView(sampleText: sampleText)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("选择声音")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.engines) {
            for engine in model.engines {
                guard !Task.isCancelled else { return }
                guard let address = engine.openAIServiceAddress, lists[engine.id] == nil,
                      HttpTTSServiceSetupView.cachedVoices(for: address).isEmpty else { continue }
                let key = speechLoginValues(engine)["apiKey"] as? String ?? ""
                if let voices = try? await HttpTTSService().voices(address: address, apiKey: key), !Task.isCancelled {
                    lists[engine.id] = voices
                    HttpTTSServiceSetupView.storeVoices(voices, for: address)
                }
            }
        }
        .task(id: selectedPreview) {
            guard selectedPreview != nil else { return }
            while preview.isPreviewActive && preview.isBuffering {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
            guard preview.isPreviewActive else { return }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            if preview.isPreviewActive { preview.stop() }
        }
        .onDisappear { stopPreview() }
    }

    private var effectiveServiceName: String { effectiveEngine?.voiceServiceDisplayName ?? "系统声音" }

    private var defaultServiceName: String {
        model.engines.first { String($0.id) == defaultEngine }?.voiceServiceDisplayName ?? "系统声音"
    }

    private var defaultVoiceName: String {
        voiceName(engineID: defaultEngine, voice: nil, systemID: systemVoice)
    }

    private var voiceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(voiceName(engineID: effectiveEngineID, voice: bookVoice?.wrappedValue.voice,
                                   systemID: bookVoice?.wrappedValue.voice ?? systemVoice))
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                    Text(bookVoice == nil ? effectiveServiceName
                         : "\(followsDefault ? "跟随默认" : "本书专用") · \(effectiveServiceName)")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                previewButton
            }
            if let error = saveError ?? preview.errorMessage {
                Text(error).font(.system(size: 13)).foregroundStyle(.red).lineLimit(1)
            }
        }
    }

    private func voiceName(engineID: String, voice: String?, systemID: String) -> String {
        guard let engine = model.engines.first(where: { String($0.id) == engineID }) else {
            return speechVoiceName(engineID, voice: systemID, engines: model.engines, defaultEngine: defaultEngine)
        }
        let current = voice ?? savedSpeechVoice(engine)
        return voices(for: engine).first { $0.id == current }.map { $0.localizedName ?? $0.name }
            ?? (engine.openAIServiceAddress == nil ? "默认" : current)
    }

    private var previewButton: some View {
        Button(preview.isPreviewActive ? "停止" : "试听") {
            if preview.isPreviewActive { stopPreview() }
            else { playPreview() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityValue(preview.isBuffering ? "正在准备音频" : (preview.isSpeaking ? "正在试听" : ""))
        .accessibilityIdentifier("speech.voicePreview")
    }

    private func voices(for engine: HttpTTS) -> [HttpTTSVoice] {
        lists[engine.id] ?? engine.openAIServiceAddress.map { HttpTTSServiceSetupView.cachedVoices(for: $0) } ?? []
    }

    private func selectedVoice(for engine: HttpTTS) -> String {
        bookVoice?.wrappedValue.voice ?? savedSpeechVoice(engine)
    }

    private func voiceRow(_ title: String, engine: String, voice: String?, id: String) -> some View {
        let match = engine == effectiveEngineID && (voice == nil || effectiveEngine.map { selectedVoice(for: $0) } == voice)
        return Button {
            choose(engine: engine, voice: voice)
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if match && followsDefault {
                    Text("默认").font(.system(size: 13)).foregroundStyle(.secondary)
                } else if match {
                    if preview.isBuffering && bookVoice == nil { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(match && !followsDefault ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func choose(engine id: String, voice: String?) {
        stopPreview()
        if let bookVoice {
            bookVoice.wrappedValue = .init(engine: id, voice: id.isEmpty ? "" : voice)
        } else {
            let previousEngine = defaultEngine
            if id.isEmpty {
                systemVoice = ""
            } else if let voice, let engine = model.engines.first(where: { String($0.id) == id }) {
                var values = speechLoginValues(engine)
                let previousVoice = values["voice"] as? String
                values["voice"] = voice
                guard let data = try? JSONSerialization.data(withJSONObject: values) else {
                    saveError = "无法保存音色"
                    return
                }
                BookSourceRuntimeStore.shared.put(sourceID: engine.sourceKey, key: "loginInfo", value: String(decoding: data, as: UTF8.self))
                if previousVoice != voice { VoiceProbeHistory.shared.remove([engine.id]) }
                if previousEngine == id, previousVoice != voice { onDefaultVoiceChanged() }
            }
            defaultEngine = id
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        playPreview(automatic: true)
    }

    private func playPreview(automatic: Bool = false) {
        let text = automatic ? String(sampleText.prefix(80)) : sampleText
        let system = bookVoice?.wrappedValue.voice ?? systemVoice
        preview.configure(followsSystemRate: true, speechRate: 5, readByPage: false, voiceIdentifier: system)
        if let engine = effectiveEngine {
            preview.speakHTTP(engine: engine.usingVoice(bookVoice?.wrappedValue.voice), text: text)
        } else if effectiveEngineID.isEmpty {
            preview.speak(text)
        } else { return }
        if automatic { selectedPreview = UUID() }
    }

    private func stopPreview() {
        preview.stop()
        selectedPreview = nil
        saveError = nil
    }
}

@MainActor
final class HttpTTSLibraryModel: ObservableObject {
    @Published private(set) var engines: [HttpTTS] = []
    @Published var errorMessage: String?
    @Published private(set) var loadError: String?
    @Published private(set) var isLoading = true

    private func repository() throws -> SQLiteConfigurationRepository {
        SQLiteConfigurationRepository(database: try LegadoDatabase(url: LegadoDatabase.defaultURL()))
    }

    func load() async {
        isLoading = true
        loadError = nil
        errorMessage = nil
        defer { isLoading = false }
        do {
            var values = try await repository().loadHttpTTS()
            let needsDefaults = values.isEmpty
            if needsDefaults { values = try bundledDefaults() }
            engines = sorted(values)
            if needsDefaults, !engines.isEmpty { try await repository().saveHttpTTS(engines) }
        } catch {
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func save(_ value: HttpTTS) async -> Bool {
        var value = value
        value.lastUpdateTime = Int64(Date().timeIntervalSince1970 * 1_000)
        var values = engines.filter { $0.id != value.id }
        values.append(value)
        guard await persist(values) else { return false }
        VoiceProbeHistory.shared.remove([value.id])
        return true
    }

    func delete(at offsets: IndexSet) async -> Bool {
        var values = engines
        let ids = offsets.map { values[$0].id }
        values.remove(atOffsets: offsets)
        guard await persist(values) else { return false }
        VoiceProbeHistory.shared.remove(Set(ids))
        return true
    }

    func previewImport(_ input: String) async throws -> HttpTTSImportResult {
        let parsed = try RuleImportInput.parse(input, kind: "httpTTS")
        switch parsed {
        case .json(let text): return try HttpTTS.inspectImport(Data(text.utf8))
        case .remote:
            guard let request = parsed.request() else { throw URLError(.badURL) }
            let response = try await URLSessionHTTPTransport().data(for: request)
            guard (200..<300).contains(response.statusCode) else {
                throw BookSourceImportError.invalidDocument("服务器返回 HTTP \(response.statusCode)")
            }
            let data = response.data
            guard data.count <= 5 * 1_024 * 1_024 else {
                throw BookSourceImportError.invalidDocument("引擎文件超过 5 MB")
            }
            return try HttpTTS.inspectImport(data)
        }
    }

    func importEngines(_ imported: [HttpTTS], defaultEngine: Int64? = nil) async -> Bool {
        let background = AppBackgroundTask(name: "legado-import")
        defer { background.end() }
        var byID = Dictionary(uniqueKeysWithValues: engines.map { ($0.id, $0) })
        for value in imported { byID[value.id] = value }
        let values = sorted(Array(byID.values))
        let affected = Set(imported.map(\.id))
        guard let defaultEngine else {
            guard await persist(values) else { return false }
            VoiceProbeHistory.shared.remove(affected)
            return true
        }
        do {
            var batch = try ConfigurationRestoreBatch()
            defer { batch.close() }
            try batch.setPreference(String(defaultEngine), key: "appTtsEngine")
            batch.databaseWrites.append { try $0.replaceHttpTTS(values) }
            try await batch.commit(LegadoDatabase(url: LegadoDatabase.defaultURL()))
            engines = values
            VoiceProbeHistory.shared.remove(affected)
            NotificationCenter.default.post(name: .legadoConfigurationChanged, object: nil)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func restoreDefaults() async {
        do {
            let defaults = try bundledDefaults()
            var byID = Dictionary(uniqueKeysWithValues: engines.filter { $0.id >= 0 }.map { ($0.id, $0) })
            for value in defaults { byID[value.id] = value }
            if await persist(Array(byID.values)) { VoiceProbeHistory.shared.remove(Set(defaults.map(\.id))) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(engines)
    }

    private func bundledDefaults() throws -> [HttpTTS] {
        guard let url = Bundle.main.url(forResource: "httpTTS", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode([HttpTTS].self, from: Data(contentsOf: url))
    }

    @discardableResult
    private func persist(_ values: [HttpTTS]) async -> Bool {
        do {
            let values = sorted(values)
            try await repository().saveHttpTTS(values)
            engines = values
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func sorted(_ values: [HttpTTS]) -> [HttpTTS] {
        values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
