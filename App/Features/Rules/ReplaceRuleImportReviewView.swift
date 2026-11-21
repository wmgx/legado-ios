import SwiftUI

struct ReplaceRuleMatchText: View {
    let rule: ReplaceRule

    var body: some View {
        Text(verbatim: "\(rule.pattern) → \(rule.replacement)")
            .font(.system(size: 13)).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
    }
}

struct ReplaceRuleImportReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: ReplaceRuleLibraryModel
    let review: ReplaceRuleLibraryModel.ImportReview
    @State private var selected: Set<Int64>
    @State private var saving = false

    init(review: ReplaceRuleLibraryModel.ImportReview) {
        self.review = review
        _selected = State(initialValue: Set((review.added + review.updated).map(\.id)))
    }

    var body: some View {
        ReadingNavigationStack {
            List {
                Section {
                    Text("新增 \(review.added.count) · 更新 \(review.updated.count) · 已有 \(review.existing.count)")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
                section("新增", rules: review.added)
                section("更新", rules: review.updated)
                section("已有", rules: review.existing)
            }
            .listStyle(.insetGrouped)
            .navigationTitle("净化规则导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("导入 \(selected.count) 条") {
                    saving = true
                    Task {
                        let count = selected.count
                        if await library.commitImport(review, selected: selected) {
                            Toast.show("已导入 \(count) 条净化规则")
                        } else if let notice = library.notice {
                            library.notice = nil
                            for rule in review.added + review.updated where selected.contains(rule.id) {
                                DiagnosticLog.shared.record(.warning, category: "净化规则导入",
                                                            message: "\(rule.name)：\(notice.detail)")
                            }
                            Toast.show("\(count) 条规则导入失败", kind: .warning)
                        }
                        saving = false
                    }
                }
                .readingProminentButtonStyle()
                .disabled(selected.isEmpty || saving)
                .frame(maxWidth: .infinity)
                .padding()
                .background(.regularMaterial)
            }
        }
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder
    private func section(_ title: String, rules: [ReplaceRule]) -> some View {
        if !rules.isEmpty {
            Section(title) {
                ForEach(rules) { rule in
                    let checked = selected.contains(rule.id)
                    Button {
                        if !selected.insert(rule.id).inserted { selected.remove(rule.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .foregroundStyle(checked ? ReadingTheme.accent : .secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.name).foregroundStyle(.primary).lineLimit(1)
                                ReplaceRuleMatchText(rule: rule)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                    .disabled(saving)
                }
            }
        }
    }
}
