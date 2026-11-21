import SwiftUI
import UniformTypeIdentifiers

struct BackupSettingsView: View {
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sources: SourceLibraryModel
    @EnvironmentObject private var rules: ReplaceRuleLibraryModel
    @EnvironmentObject private var activity: ReadingActivityModel
    @EnvironmentObject private var rss: RSSLibraryModel
    @EnvironmentObject private var subscriptions: RuleSubscriptionModel
    @AppStorage("lastReadingBackup") private var lastExport: Double = 0
    @State private var choosing = false
    @State private var file: BackupFile?

    private var data: BackupData {
        .init(library: library, sources: sources, rules: rules, activity: activity, rss: rss, subscriptions: subscriptions)
    }

    var body: some View {
        Form {
            Section("导出") {
                NavigationLink("导出备份") { BackupExportView(data: data, lastExport: $lastExport) }
                if lastExport > 0 {
                    HStack {
                        Text("上次导出")
                        Spacer()
                        Text(backupDate(Date(timeIntervalSince1970: lastExport)))
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button {
                    choosing = true
                } label: {
                    HStack {
                        Text("从文件导入")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            } header: {
                Text("导入")
            } footer: {
                Text("支持本 App 与安卓「阅读」的备份文件。")
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip]) {
            switch $0 {
            case .success(let url): file = BackupFile(url: url)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { file = BackupFile(error: error.localizedDescription) }
            }
        }
        .sheet(item: $file) { file in
            NavigationView {
                BackupImportView(file: file, data: data) {
                    self.file = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        choosing = true
                    }
                }
            }
            .navigationViewStyle(.stack)
        }
    }
}

private struct BackupFile: Identifiable {
    let id = UUID()
    var url: URL?
    var error: String?
}

private struct BackupExportView: View {
    let data: BackupData
    @Binding var lastExport: Double
    @State private var backup: ReadingBackup?
    @State private var selected: Set<BackupCategory> = []
    @State private var sizes: [BackupCategory: Int64]?
    @State private var secrets = false
    @State private var working = false
    @State private var error: String?
    @State private var share: BackupFile?

    var body: some View {
        Form {
            Section("内容") {
                ForEach(BackupCategory.allCases.filter { !$0.paths.isEmpty }) { category in
                    let count = backup?.count(category) ?? 0
                    Toggle(isOn: selection(category, in: $selected)) { countLabel(category, count: count) }
                        .disabled(count == 0 || working)
                }
            }
            Section("文件") {
                ForEach([BackupCategory.local, .downloads]) { category in
                    Toggle(isOn: selection(category, in: $selected)) {
                        HStack {
                            Text(category.rawValue)
                            Spacer()
                            if let sizes {
                                Text(ByteCountFormatter.string(fromByteCount: sizes[category, default: 0], countStyle: .file))
                                    .font(.system(size: 15)).foregroundStyle(.secondary)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }.disabled(sizes == nil || backup?.count(category) == nil || working)
                }
            }
            Section {
                Toggle("包含密钥和登录信息", isOn: $secrets).disabled(working)
            } header: {
                Text("隐私")
            } footer: {
                Text("开启后，备份文件里会有朗读服务密钥和网站登录信息，请勿随意分享。")
            }
            Section {
                if error != nil, sizes == nil {
                    ReadingLoadError(title: "备份数据加载失败") { Task { await load() } }
                } else {
                    backupButton(working ? "正在导出…" : "导出", working: working) { Task { await export() } }
                        .disabled(selected.isEmpty || working || sizes == nil)
                }
            }
        }
        .navigationTitle("导出备份")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: error) { error in
            guard let error, sizes != nil else { return }
            Toast.reportFailure("备份导出失败", category: "备份", subject: "备份文件", reason: error)
            self.error = nil
        }
        .sheet(item: $share, onDismiss: cleanExport) { item in
            if let url = item.url { BackupShare(url: url) }
        }
    }

    @State private var outputFolder: URL?

    private func cleanExport() {
        if let outputFolder { try? FileManager.default.removeItem(at: outputFolder) }
        outputFolder = nil
    }

    private func load() async {
        do {
            var snapshot = try await data.snapshot()
            backup = snapshot
            selected = Set(BackupCategory.allCases.filter { (snapshot.count($0) ?? 0) > 0 })
            let files = try await data.files()
            sizes = try await Task.detached(priority: .utility) {
                var sizes: [BackupCategory: Int64] = [:]
                for (path, url) in files {
                    let category: BackupCategory = path.hasPrefix(BackupCategory.local.filePrefix) ? .local : .downloads
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    sizes[category, default: 0] += Int64(size)
                }
                return sizes
            }.value
            snapshot.files = files
            backup = snapshot
        } catch { self.error = error.localizedDescription }
    }

    private func export() async {
        guard !working, !selected.isEmpty else { return }
        working = true
        defer { working = false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            var snapshot = try await data.snapshot()
            snapshot.files = try await data.files()
            let contents = try await data.prepare(snapshot, selected: selected, secrets: secrets)
            let url = folder.appendingPathComponent("小浣熊阅读备份-\(backupDate(Date(), format: "yyyyMMdd-HHmm")).zip")
            try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try contents.write(to: url)
            }.value
            outputFolder = folder
            lastExport = Date().timeIntervalSince1970
            share = BackupFile(url: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            self.error = error.localizedDescription
        }
    }
}

private struct BackupShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct BackupImportView: View {
    @Environment(\.dismiss) private var dismiss
    let file: BackupFile
    let data: BackupData
    let reselect: () -> Void
    @State private var backup: ReadingBackup?
    @State private var selected: Set<BackupCategory> = []
    @State private var secrets = false
    @State private var overwrite = false
    @State private var confirming = false
    @State private var working = false
    @State private var error: String?
    @State private var results: [BackupData.Result]?
    @State private var redacted: [HttpTTS] = []
    @StateObject private var speech = HttpTTSLibraryModel()

    private var staging: URL { ConfigurationRestoreBatch.extractionDirectory(for: file.id) }

    var body: some View {
        Group {
            if let results { complete(results) }
            else if let error {
                ReadingUnavailableView {
                    Label("无法读取这个文件", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重新选择", action: reselect).buttonStyle(.borderedProminent)
                }
            } else if let backup { preview(backup) }
            else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在读取备份…")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("导入备份")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if results == nil { Button("取消") { dismiss() }.disabled(working) }
            }
        }
        .interactiveDismissDisabled(working)
        .disabled(working)
        .overlay {
            if working {
                ZStack {
                    Color.black.opacity(0.2).ignoresSafeArea()
                    ProgressView("正在恢复备份…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                .accessibilityAddTraits(.isModal)
            }
        }
        .task {
            guard backup == nil, let url = file.url else { error = file.error; return }
            let directory = staging
            do {
                try ConfigurationRestoreBatch.prepareDirectory(directory)
                let value = try await Task.detached(priority: .utility) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try ReadingBackup.read(from: url, extractingTo: directory)
                }.value
                try Task.checkCancellation()
                backup = value
                selected = Set(BackupCategory.allCases.filter { value.count($0) != nil })
                secrets = value.includesSecrets
            } catch {
                try? FileManager.default.removeItem(at: directory)
                self.error = "备份格式不受支持或文件已损坏。"
            }
        }
        .onDisappear {
            if results == nil { try? FileManager.default.removeItem(at: staging) }
        }
    }

    private func preview(_ backup: ReadingBackup) -> some View {
        Form {
            Section {
                Text(backup.manifest.map { "小浣熊阅读备份 · " + backupDate($0.createdAt) } ?? "安卓「阅读」备份")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
            }
            Section("内容") {
                ForEach(BackupCategory.allCases) { category in
                    if let count = backup.count(category) {
                        Toggle(isOn: selection(category, in: $selected)) { countLabel(category, count: count) }
                    }
                }
                if backup.includesSecrets { Toggle("导入密钥和登录信息", isOn: $secrets) }
            }
            Section("方式") {
                Picker("方式", selection: $overwrite) {
                    Text("合并（推荐）").tag(false)
                    Text("覆盖").tag(true)
                }.pickerStyle(.inline).labelsHidden()
            }
            Section {
                backupButton(working ? "正在导入…" : "导入", working: working, destructive: overwrite) {
                    if overwrite { confirming = true } else { Task { await restore(backup) } }
                }.disabled(selected.isEmpty || working)
            }
        }
        .disabled(working)
        .alert("确认覆盖", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("覆盖", role: .destructive) { Task { await restore(backup) } }
        } message: {
            Text("将替换当前的 \(BackupCategory.allCases.filter(selected.contains).map(\.rawValue).joined(separator: "、"))，此操作不能撤销")
        }
    }

    private func complete(_ results: [BackupData.Result]) -> some View {
        let hasError = results.contains { $0.error != nil }
        return Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: hasError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 48)).foregroundStyle(hasError ? .orange : .green)
                    Text(hasError ? "恢复失败" : "恢复详情").font(.title2.bold())
                }.frame(maxWidth: .infinity).padding(.vertical, 16)
            }
            Section {
                ForEach(results) { result in
                    HStack(alignment: .firstTextBaseline) {
                        Text(result.id.rawValue)
                        Spacer()
                        if let error = result.error { Text("失败：\(error)").foregroundStyle(.red) }
                        else {
                            let unchanged = result.unchanged > 0 ? " · 未变化 \(result.unchanged)" : ""
                            Text("新增 \(result.added) · 更新 \(result.updated)" + unchanged).foregroundStyle(.secondary)
                        }
                    }
                }
                if !redacted.isEmpty {
                    DisclosureGroup {
                        ForEach(redacted) { engine in
                            NavigationLink(engine.name) {
                                if engine.openAIServiceAddress != nil {
                                    HttpTTSServiceSetupView(library: speech, engine: engine)
                                } else {
                                    HttpTTSEditorView(engine: engine) { await speech.save($0) }
                                }
                            }
                        }
                    } label: {
                        Text("\(redacted.count) 个朗读服务需要重新填写密钥").foregroundStyle(.orange)
                    }
                }
                let skipped = (backup?.skipped ?? []) + results.flatMap(\.skipped)
                if !skipped.isEmpty {
                    DisclosureGroup("已跳过 \(skipped.count) 项本 App 不支持的内容") {
                        ForEach(Array(skipped.enumerated()), id: \.offset) { item in Text(item.element) }
                    }
                }
            }
            Section { backupButton("完成") { dismiss() } }
        }
    }

    private func restore(_ backup: ReadingBackup) async {
        guard !working else { return }
        working = true
        defer {
            working = false
            try? FileManager.default.removeItem(at: staging)
        }
        let applied = await data.restore(backup, selected: selected, overwrite: overwrite, secrets: secrets)
        if applied.contains(where: { $0.id == .speech && $0.error == nil }) {
            await speech.load()
            redacted = (try? data.speechNeedingCredentials(speech.engines, backup: backup, secrets: secrets)) ?? []
        }
        if applied.allSatisfy({ $0.error == nil && $0.skipped.isEmpty }),
           redacted.isEmpty, backup.skipped.isEmpty {
            Toast.show("已恢复 \(applied.count) 类备份数据")
            dismiss()
        } else {
            results = applied
        }
    }
}

private func selection(_ category: BackupCategory, in values: Binding<Set<BackupCategory>>) -> Binding<Bool> {
    Binding { values.wrappedValue.contains(category) } set: {
        if $0 { values.wrappedValue.insert(category) } else { values.wrappedValue.remove(category) }
    }
}

@MainActor
private func countLabel(_ category: BackupCategory, count: Int) -> some View {
    HStack {
        Text(category.rawValue).font(.system(size: 17))
        Spacer()
        Text(count == 0 ? "0" : "\(count) \(category == .shelf || category == .local ? "本" : "条")")
            .font(.system(size: 15)).foregroundStyle(.secondary)
    }
}

@MainActor
private func backupButton(_ title: String, working: Bool = false, destructive: Bool = false, action: @escaping () -> Void) -> some View {
    Button(role: destructive ? .destructive : nil, action: action) {
        HStack {
            if working { ProgressView().controlSize(.small).tint(.white) }
            Text(title)
        }.frame(maxWidth: .infinity).frame(height: 50)
    }
    .buttonStyle(.borderedProminent)
    .tint(destructive ? Color(red: 0.73, green: 0.13, blue: 0.16) : ReadingTheme.accentFill)
    .buttonBorderShape(.roundedRectangle(radius: 12))
    .padding(.vertical, 4)
    .listRowInsets(EdgeInsets())
    .listRowBackground(Color.clear)
}

private func backupDate(_ date: Date, format: String = "yyyy-MM-dd HH:mm") -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    return formatter.string(from: date)
}
