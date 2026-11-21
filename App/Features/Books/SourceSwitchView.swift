import SwiftUI

@MainActor
final class SourceSwitchViewModel: ObservableObject {
    enum State: Equatable { case idle, searching, ready, empty }

    @Published private(set) var state: State = .idle
    @Published private(set) var candidates: [BookSourceCandidate] = []
    @Published private(set) var switchingID: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var verified: [String: BookSourceSwitchReport] = [:]
    @Published private(set) var checked = Set<String>()

    @Published private(set) var scores: [String: Int] = [:]

    private let book: Book
    var bookName: String { book.name }
    var currentSourceName: String { book.originName }
    private let service: BookSourceSwitchService
    private var selectionGeneration = 0

    init(book: Book, service: BookSourceSwitchService = .init(), candidates: [BookSourceCandidate] = []) {
        self.book = book
        self.service = service
        self.candidates = candidates
        state = candidates.isEmpty ? .idle : .ready
    }

    func load(sources: [BookSource]) async {
        scores = await SourceQuality.shared.scores()
        guard state == .idle else { return }
        state = .searching
        let generation = selectionGeneration
        for await update in await service.validatedCandidateUpdates(for: book, sources: sources) {
            guard !Task.isCancelled else { state = candidates.isEmpty ? .idle : .ready; return }
            guard generation == selectionGeneration else { return }
            switch update {
            case .checking(let candidate): candidates.append(candidate)
            case .checked(let candidate, let report):
                checked.insert(candidate.id)
                verified[candidate.id] = report
                scores = await SourceQuality.shared.scores()
            }
        }
        guard !Task.isCancelled else { state = candidates.isEmpty ? .idle : .ready; return }
        state = candidates.isEmpty ? .empty : .ready
    }

    func select(
        _ candidate: BookSourceCandidate, sources: [BookSource],
        save: @MainActor (BookSourceSwitchReport, BookSource) async -> Bool
    ) async -> Bool {
        guard switchingID == nil, !Task.isCancelled, let report = verified[candidate.id],
              let source = sources.first(where: { $0.bookSourceUrl == candidate.book.origin }) else { return false }
        switchingID = candidate.id
        errorMessage = nil
        defer { switchingID = nil }
        guard await save(report, source) else {
            errorMessage = "无法保存换源后的目录和阅读进度，请重试。"
            return false
        }
        return true
    }

    func retry(_ candidate: BookSourceCandidate, sources: [BookSource]) async {
        guard checked.contains(candidate.id), verified[candidate.id] == nil,
              let source = sources.first(where: { $0.id == candidate.book.origin }) else { return }
        let generation = selectionGeneration
        checked.remove(candidate.id)
        let report = await service.prepareSwitch(current: book, candidate: candidate.book, source: source, persistsDirectory: false)
        guard generation == selectionGeneration, !Task.isCancelled else { return }
        checked.insert(candidate.id)
        verified[candidate.id] = report
        scores = await SourceQuality.shared.scores()
    }

    var sortedCandidates: [BookSourceCandidate] {
        candidates.sorted {
            let left = SourceQuality.rank(scores[$0.book.origin])
            let right = SourceQuality.rank(scores[$1.book.origin])
            return left == right ? $0.score > $1.score : left > right
        }
    }

    func clearError() { errorMessage = nil }
    func cancelSelection() { selectionGeneration &+= 1 }
}

struct SourceSwitchView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: SourceSwitchViewModel
    let sources: [BookSource]
    let onSwitched: @MainActor (BookSourceSwitchReport, BookSource) async -> Bool

    init(
        book: Book,
        sources: [BookSource],
        demoCandidates: [BookSourceCandidate] = [],
        onSwitched: @escaping @MainActor (BookSourceSwitchReport, BookSource) async -> Bool
    ) {
        self.sources = sources
        self.onSwitched = onSwitched
        _model = StateObject(wrappedValue: SourceSwitchViewModel(book: book, candidates: demoCandidates))
    }

    var body: some View {
        Group {
            if model.candidates.isEmpty && (model.state == .searching || model.state == .idle) {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("正在查找同名作品并校验目录、正文…").foregroundStyle(.secondary)
                }
            } else if model.state == .empty {
                ReadingUnavailableView(
                    "没有可用换源",
                    systemImage: "arrow.triangle.2.circlepath",
                    description: Text("仅显示书名一致的候选，并优先匹配作者。请确认其他书源已启用且支持搜索。")
                )
            } else {
                List {
                    if !model.currentSourceName.isEmpty {
                        Label("当前书源 · \(model.currentSourceName)", systemImage: "checkmark")
                            .foregroundStyle(.secondary)
                    }
                    if model.state == .searching {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在查找并校验，已通过的结果可直接换源")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.sortedCandidates) { candidate in candidateRow(candidate) }
                }
                .listStyle(.insetGrouped)
                .readingScrollContentBackgroundHidden()
                .background(ReadingTheme.canvas)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReadingTheme.canvas)
        .navigationTitle("为《\(model.bookName)》换源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(model.switchingID != nil) }
        }
        .task { await model.load(sources: sources) }
        .interactiveDismissDisabled(model.switchingID != nil)
        .onDisappear { model.cancelSelection() }
    }

    private func candidateRow(_ candidate: BookSourceCandidate) -> some View {
        let available = model.verified[candidate.id] != nil
        let failed = model.checked.contains(candidate.id) && !available
        return HStack {
            Button {
                Task {
                    if await model.select(candidate, sources: sources, save: onSwitched) {
                        let message = "已换源至\(candidate.book.originName)"
                        DiagnosticLog.shared.record(category: "换源", message: message)
                        Toast.show(message)
                        dismiss()
                    } else if let error = model.errorMessage {
                        Toast.reportFailure("换源保存失败", category: "换源", subject: candidate.book.originName, reason: error)
                    }
                }
            } label: {
                HStack(spacing: 13) {
                    Image(systemName: "network")
                        .foregroundStyle(ReadingTheme.accent)
                        .frame(width: 42, height: 42)
                        .background(ReadingTheme.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(candidate.book.originName).font(.headline).foregroundStyle(.primary)
                        Text(sourceHost(candidate.book.origin))
                            .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Text(candidate.book.author.isEmpty ? "作者信息缺失" : candidate.book.author)
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text(available ? "目录和当前章节正文可读" : failed ? "目录或正文验证失败，暂不可用" : "正在校验目录和当前章节正文…")
                            .font(.caption).foregroundStyle(available ? .green : .secondary)
                        if let latest = candidate.book.latestChapterTitle, !latest.isEmpty {
                            Text(latest).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    SourceQualityPill(score: model.scores[candidate.book.origin])
                    if model.switchingID == candidate.id || !model.checked.contains(candidate.id) {
                        ProgressView()
                    } else if available {
                        Image(systemName: "arrow.right.circle.fill").foregroundStyle(ReadingTheme.coral)
                    } else {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 5)
            }
            .disabled(model.switchingID != nil || !available)
            .accessibilityIdentifier("sourceSwitch.candidate.\(candidate.id)")
            if failed {
                Button("重试") { Task { await model.retry(candidate, sources: sources) } }
                    .buttonStyle(.borderless)
                    .disabled(model.switchingID != nil)
            }
        }
    }
}

struct SourceQualityPill: View {
    let score: Int?

    var body: some View {
        let color: Color = score.map { $0 >= 80 ? .green : $0 >= 60 ? .yellow : .red } ?? .gray
        Text(score.map(String.init) ?? "未知")
            .font(.system(size: 12, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.23), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.7), lineWidth: 0.5))
            .foregroundStyle(.primary)
            .fixedSize()
            .accessibilityLabel(score.map { "质量 \($0) 分" } ?? "质量未知")
    }
}
