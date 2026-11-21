import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReplaceRuleManagementView: View {
    @State private var query = ""
    @State private var showsContent = false

    var body: some View {
        VStack(spacing: 0) {
            if showsContent {
                ReplaceRuleManagementContent(query: $query)
            } else {
                ManagementListPlaceholder()
                    .background(ManagementFirstFrame { showsContent = true })
            }
        }
        .background(ReadingTheme.groupedCanvas)
        .navigationTitle("净化规则")
        .navigationBarTitleDisplayMode(.inline)
        .readingSearchable(text: $query, prompt: "名称、匹配内容或分组", isReady: showsContent)
    }
}

struct ManagementListPlaceholder: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("分组")
                Spacer()
                Text("全部").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ManagementFirstFrame: UIViewRepresentable {
    var onDisplay: () -> Void

    func makeUIView(context: Context) -> FrameView {
        FrameView()
    }

    func updateUIView(_ view: FrameView, context: Context) {
        view.onDisplay = onDisplay
    }

    final class FrameView: UIView {
        var onDisplay: (() -> Void)?
        private var link: CADisplayLink?
        private var receivedTick = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            link = nil
            guard window != nil else { return }
            receivedTick = false
            let display = CADisplayLink(target: self, selector: #selector(tick))
            display.add(to: .main, forMode: .common)
            link = display
        }

        @objc private func tick() {
            // The first tick can precede the transaction that presents this view.
            guard receivedTick else { receivedTick = true; return }
            link?.invalidate()
            link = nil
            onDisplay?()
        }
    }
}

private struct ReplaceRuleManagementContent: View {
    @EnvironmentObject private var library: ReplaceRuleLibraryModel
    @State private var showsImporter = false
    @State private var showsTextImporter = false
    @State private var showsQRImporter = false
    @State private var editingRule: ReplaceRule?
    @State private var startsWithTest = false
    @Binding var query: String
    @State private var group: String?

    private let builtinGroup = "内置净化"

    private var filtered: [ReplaceRule] {
        library.rules.filter { rule in
            (group == nil || rule.group == group) && (query.isEmpty || rule.name.localizedCaseInsensitiveContains(query)
                || rule.pattern.localizedCaseInsensitiveContains(query) || (rule.group?.localizedCaseInsensitiveContains(query) ?? false))
        }
    }

    var body: some View {
        let visibleRules = filtered
        let builtins = visibleRules.filter { $0.group == builtinGroup }
        let userRules = visibleRules.filter { $0.group != builtinGroup }
        VStack(spacing: 0) {
            HStack {
                Text("分组")
                    .accessibilityHidden(true)
                Spacer()
                Picker("分组", selection: $group) {
                    Text("全部").tag(String?.none)
                    ForEach(Array(Set(library.rules.compactMap(\.group))).sorted {
                        if $0 == builtinGroup { return $1 != builtinGroup }
                        if $1 == builtinGroup { return false }
                        return $0 < $1
                    }, id: \.self) {
                        Text($0).tag(String?.some($0))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            if !library.hasLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if library.rules.isEmpty {
                List {
                    ReadingUnavailableView("还没有净化规则", systemImage: "wand.and.stars", description: Text("新建规则，或导入 Legado 净化规则。"))
                    Button("新建规则", systemImage: "plus") { edit(library.newRule()) }
                }
                .listStyle(.insetGrouped)
            } else {
                List {
                    Section {
                        ReadingLabeledContent("已启用", value: "\(library.rules.filter(\.isEnabled).count) / \(library.rules.count)")
                    }
                    if !builtins.isEmpty {
                        Section {
                            ForEach(builtins) { ruleRow($0) }
                                .onDelete { delete($0, from: builtins) }
                        } header: {
                            HStack {
                                Text(builtinGroup)
                                Text("内置").font(.caption2)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.secondary.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                    if !userRules.isEmpty {
                        Section {
                            ForEach(userRules) { ruleRow($0) }
                                .onDelete { delete($0, from: userRules) }
                                .onMove { offsets, destination in
                                    Task { await library.move(from: offsets, to: destination) }
                                }
                                .moveDisabled(group != nil || !query.isEmpty)
                        } footer: { Text("长按可复制或测试，拖动排序决定执行顺序。") }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ReadingTheme.groupedCanvas)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(library.rules.isEmpty || group != nil || !query.isEmpty) }
            ToolbarItem(placement: .primaryAction) {
                Menu("更多", systemImage: "plus") {
                    Button("新建规则", systemImage: "plus") { edit(library.newRule()) }
                    Button("从文件导入", systemImage: "doc.badge.plus") { showsImporter = true }
                    Button("URL 或粘贴 JSON", systemImage: "link.badge.plus") { showsTextImporter = true }
                    Button("二维码导入", systemImage: "qrcode.viewfinder") { showsQRImporter = true }
                    ReadingShareLink(lazyText: { exportJSON }) { Label("导出全部规则", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .fullScreenCover(item: $editingRule) { ReplaceRuleEditorView(rule: $0, startsWithTest: startsWithTest).environmentObject(library) }
        .sheet(isPresented: $showsQRImporter) { QRCodeImportView { value in Task { await library.importText(value) } } }
        .sheet(isPresented: $showsTextImporter) { ReplaceRuleTextImportView().environmentObject(library) }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await library.importFiles(urls) }
            case .failure(let error): library.notice = .init(kind: .error, title: "无法选择文件", detail: error.localizedDescription)
            }
        }
        .overlay {
            if library.notice?.title == "净化规则读取失败" {
                ReadingLoadError(title: "净化规则读取失败") {
                    library.notice = nil
                    Task { await library.load() }
                }
                .background(ReadingTheme.canvas)
            }
        }
        .onChange(of: library.notice?.id) { _ in
            guard editingRule == nil, library.pendingImport == nil, let notice = library.notice,
                  notice.title != "净化规则读取失败" else { return }
            library.notice = nil
            if notice.kind == .success {
                DiagnosticLog.shared.record(category: "净化规则", message: notice.title)
                Toast.show(notice.title)
            }
            else { Toast.reportFailure(notice.title, category: "净化规则", subject: notice.title, reason: notice.detail) }
        }
    }
    private func ruleRow(_ rule: ReplaceRule) -> some View {
        HStack(spacing: 12) {
            Button { edit(rule) } label: {
                HStack(spacing: 12) {
                    Image(systemName: rule.isRegex ? "textformat.alt" : "character.cursor.ibeam")
                        .foregroundStyle(rule.isEnabled ? ReadingTheme.accent : .secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.name.isEmpty ? rule.pattern : rule.name).foregroundStyle(.primary).lineLimit(1)
                    }
                    Spacer()
                }
            }.buttonStyle(.plain)
            Toggle("启用", isOn: Binding(get: { rule.isEnabled }, set: { value in Task { await library.setEnabled(value, for: rule.id) } }))
                .labelsHidden().accessibilityLabel("启用\(rule.name)")
        }
        .contextMenu {
            Button("编辑", systemImage: "pencil") { edit(rule) }
            Button("测试", systemImage: "play") { edit(rule, test: true) }
            Button("复制", systemImage: "doc.on.doc") { edit(library.newRule(copying: rule)) }
            Button("删除", systemImage: "trash", role: .destructive) { Task { await library.remove(id: rule.id) } }
        }
    }

    private func delete(_ offsets: IndexSet, from rules: [ReplaceRule]) {
        let ids = offsets.map { rules[$0].id }
        Task { for id in ids { await library.remove(id: id) } }
    }

    private func edit(_ rule: ReplaceRule, test: Bool = false) { startsWithTest = test; editingRule = rule }
    private var exportJSON: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(library.rules)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

private struct ReplaceRuleTextImportView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: ReplaceRuleLibraryModel
    @State private var value = ""
    var body: some View {
        ReadingNavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴净化规则 JSON、HTTP(S) 链接或 Legado 净化规则深链。").font(.footnote).foregroundStyle(.secondary)
                SyntaxCodeEditor(text: $value, language: .json)
            }.padding()
            .navigationTitle("导入净化规则").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        let text = value
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            await library.importText(text)
                        }
                    }.disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
