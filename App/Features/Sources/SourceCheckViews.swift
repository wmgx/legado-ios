import SwiftUI

struct SourceCheckSection: View {
    @EnvironmentObject private var library: SourceLibraryModel
    @Binding var onlyFailed: Bool
    let confirmDeletion: (Set<String>) -> Void

    var body: some View {
        if library.showCheckSummary {
            Section {
                if let task = library.checkTask {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("正在检测 \(library.checkedCount) / \(library.checkTotal)")
                            ProgressView(value: Double(library.checkedCount), total: Double(library.checkTotal))
                                .progressViewStyle(.linear)
                        }
                        Button("停止") { task.cancel() }.buttonStyle(.borderless)
                    }
                } else {
                    let failed = library.failedCheckIDs
                    HStack {
                        Text("可用 \(library.checkedIDs.count - failed.count) · 失效 \(failed.count)")
                        Spacer()
                        Menu("操作", systemImage: "ellipsis.circle") {
                            Button {
                                onlyFailed.toggle()
                            } label: {
                                if onlyFailed { Label("仅看失效", systemImage: "checkmark") }
                                else { Text("仅看失效") }
                            }
                            Button("失效的移入“失效”分组") {
                                Task { await library.addGroup("失效", to: failed) }
                            }.disabled(failed.isEmpty)
                            Button("删除全部失效", role: .destructive) { confirmDeletion(failed) }
                                .disabled(failed.isEmpty)
                        }
                        .labelStyle(.iconOnly)
                    }
                    .swipeActions {
                        Button("关闭", systemImage: "xmark") {
                            library.showCheckSummary = false
                            onlyFailed = false
                        }.tint(.gray)
                    }
                }
            }
        }
    }
}

struct SourceRow: View {
    @EnvironmentObject private var library: SourceLibraryModel
    let source: BookSource
    var number: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(source.bookSourceName).font(.body).lineLimit(2)
                if !source.enabled {
                    Text("已停用").font(.system(size: 13)).foregroundStyle(.secondary).fixedSize()
                }
                if library.checkResults[source.id]?.available == false {
                    Text("失效").font(.system(size: 13)).foregroundStyle(.red).fixedSize()
                }
            }
            Text((number.map { "#\($0) · " } ?? "") + source.listSubtitle)
                .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}

struct SourceLastCheck: View {
    let result: SourceCheckResult

    var body: some View {
        let time = result.checkedAt.formatted(.dateTime.hour().minute().locale(Locale(identifier: "zh_CN")))
        let day = Calendar.current.isDateInToday(result.checkedAt)
            ? "今天" : result.checkedAt.formatted(date: .abbreviated, time: .omitted)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(result.available ? "可用" : "失效") · \(result.milliseconds) ms · \(day) \(time)")
            if let reason = result.reason {
                Text(reason).font(.system(size: 13)).foregroundStyle(.red).lineLimit(1)
            }
        }
    }
}
