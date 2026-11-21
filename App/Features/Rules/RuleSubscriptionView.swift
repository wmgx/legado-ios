import SwiftUI

struct RuleSubscriptionView: View {
    @EnvironmentObject private var bookSources: SourceLibraryModel
    @EnvironmentObject private var replaceRules: ReplaceRuleLibraryModel
    @EnvironmentObject private var model: RuleSubscriptionModel
    @State private var editing: RuleSub?

    @State private var loading = Set<Int64>()
    @State private var rowErrors: [Int64: String] = [:]

    private var visibleValues: [RuleSub] { model.values.filter { $0.type != 1 } }

    var body: some View {
        List {
            if model.loadFailed {
                ReadingLoadError(title: "规则订阅读取失败") { Task { await model.load() } }
            } else if visibleValues.isEmpty { ReadingUnavailableView("没有规则订阅", systemImage: "link.badge.plus") }
            ForEach(visibleValues) { value in
                VStack(alignment: .leading, spacing: 5) {
                    Button { open(value) } label: {
                        HStack(spacing: 12) {
                            Text(typeName(value.type)).font(.caption.bold()).foregroundStyle(ReadingTheme.accent).frame(width: 48)
                            VStack(alignment: .leading, spacing: 4) { Text(value.name.isEmpty ? value.url : value.name).foregroundStyle(.primary); Text(value.url).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer()
                            if loading.contains(value.id) { ProgressView().controlSize(.small) }
                            if value.autoUpdate { Image(systemName: value.silentUpdate ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath.circle").foregroundStyle(.secondary) }
                            if model.pendingIDs.contains(value.id) { Text("有更新").font(.caption2).foregroundStyle(.orange) }
                        }
                    }.disabled(!loading.isEmpty)
                    if let error = rowErrors[value.id] {
                        Text(error).font(.system(size: 13)).foregroundStyle(.red).lineLimit(1)
                    }
                }.swipeActions(edge: .leading) { Button("编辑", systemImage: "pencil") { editing = value }.tint(.blue) }
            }.onDelete { offsets in
                let ids = Set(offsets.compactMap { visibleValues.indices.contains($0) ? visibleValues[$0].id : nil })
                let sourceOffsets = IndexSet(model.values.indices.filter { ids.contains(model.values[$0].id) })
                Task { await model.remove(at: sourceOffsets) }
            }
        }
        .navigationTitle("规则订阅")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("新建", systemImage: "plus") { editing = RuleSub() } }; ToolbarItem(placement: .primaryAction) { EditButton() } }
        .task { await model.load() }
        .fullScreenCover(item: $editing) { value in
            RuleSubscriptionEditView(value: value, errorMessage: $model.errorMessage) { await model.save($0) }
        }
        .onChange(of: model.errorMessage) { error in
            guard let error, editing == nil else { return }
            Toast.reportFailure("订阅操作失败", category: "规则订阅", subject: "订阅列表", reason: error)
            model.errorMessage = nil
        }
    }

    private func open(_ value: RuleSub) {
        guard loading.insert(value.id).inserted else { return }
        rowErrors[value.id] = nil
        Task {
            defer { loading.remove(value.id) }
            do {
                switch value.type {
                case 2: try await replaceRules.previewImport(value.url)
                default: await bookSources.previewRemoteURL(value.url) { rowErrors[value.id] = $0.localizedDescription }
                }
                if rowErrors[value.id] == nil { model.clearPending(value.id) }
            } catch {
                rowErrors[value.id] = error.localizedDescription
            }
        }
    }
    private func typeName(_ type: Int) -> String { type == 2 ? "净化" : "书源" }
}

private struct RuleSubscriptionEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var value: RuleSub
    @State private var saving = false
    @Binding var errorMessage: String?
    let save: (RuleSub) async -> Bool
    init(value: RuleSub, errorMessage: Binding<String?>, save: @escaping (RuleSub) async -> Bool) {
        _value = State(initialValue: value)
        _errorMessage = errorMessage
        self.save = save
    }
    var body: some View {
        ReadingNavigationStack {
            Form {
                Picker("类型", selection: $value.type) { Text("书源").tag(0); Text("净化规则").tag(2) }
                TextField("名称", text: $value.name)
                ReadingTextField("订阅URL", text: $value.url, axis: .vertical).textInputAutocapitalization(.never).disableAutocorrection(true)
                ReadingInlineError(errorMessage)
                Toggle("自动更新", isOn: $value.autoUpdate)
                if value.autoUpdate {
                    Stepper("更新间隔：\(value.updateInterval) 小时", value: $value.updateInterval, in: 1...720)
                    Toggle("静默更新", isOn: $value.silentUpdate)
                }
            }.navigationTitle("规则订阅").onDisappear { errorMessage = nil }.toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(saving ? "保存中…" : "保存") { saving = true; Task { if await save(value) { dismiss() }; saving = false } }.disabled(saving || value.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }
    }
}
