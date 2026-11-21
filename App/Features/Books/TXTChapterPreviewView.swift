import SwiftUI

struct TXTChapterPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    var file: LocalBookImportFile?
    var existing: Book?
    var currentChapter: BookChapter?
    var onApply: (Book, [BookChapter]) -> Void = { _, _ in }

    @State private var staged: StagedLocalFile?
    @State private var book: Book?
    @State private var rules: [TxtTocRule] = []
    @State private var counts: [Int64: Int] = [:]
    @State private var report: LocalBookImportReport?
    @State private var mode = LocalBookService.lengthBasedTOC
    @State private var name = ""
    @State private var author = ""
    @State private var detent = ReadingSheetDetent.large
    @State private var preparing = true
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section {
                    TextField("书名", text: $name)
                    TextField("作者", text: $author)
                }
                if preparing {
                    ProgressView("正在计算分章…")
                } else if let report {
                    let chapters = report.chapters.filter { !$0.isVolume }
                    Section {
                        HStack {
                            Text("识别为 \(chapters.count) 章 · 规则：\(ruleName)")
                                .font(.subheadline)
                            Spacer()
                            Menu("换规则") {
                                ForEach(rules) { rule in
                                    Button("\(rule.name) · \(counts[rule.id, default: 0]) 章") {
                                        mode = storedRule(rule)
                                    }.disabled(counts[rule.id, default: 0] == 0)
                                }
                                Button("按字数分段") { mode = LocalBookService.lengthBasedTOC }
                            }
                        }
                    }
                    Section {
                        ForEach(chapters.prefix(20)) { chapter in
                            HStack {
                                Text(chapter.title)
                                Spacer()
                                Text(chapter.wordCount ?? "")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        if chapters.count > 20 {
                            Text("… 共 \(chapters.count) 章").foregroundStyle(.secondary)
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(saving)
            .navigationTitle(existing == nil ? "分章预览" : "重新分章")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { Task { await save() } } label: {
                    Text(existing == nil ? "加入书架" : "应用")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .foregroundStyle(ReadingTheme.onAccent)
                        .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.45)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .background(.regularMaterial)
            }
        }
        .interactiveDismissDisabled(saving)
        .readingPresentationDetents([.medium, .large], selection: $detent)
        .task { await prepare() }
        .task(id: mode) { if book != nil { await loadPreview() } }
        .onDisappear {
            guard let file = staged, !saving else { return }
            staged = nil
            Task { try? await library.localFiles.finishImport(file, keepingBook: false) }
        }
    }

    private var canSave: Bool {
        !preparing && !saving && report?.book.tocUrl == mode && report?.chapters.isEmpty == false
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var ruleName: String {
        mode == LocalBookService.lengthBasedTOC ? "按字数分段"
            : rules.first(where: { storedRule($0) == mode })?.name ?? "本书目录规则"
    }

    private func storedRule(_ rule: TxtTocRule) -> String {
        rule.rule + TxtTocRuleSelector.separator + rule.replacement
    }

    private func prepare() async {
        guard book == nil else { return }
        do {
            let configured = try? await LegadoDatabase(url: LegadoDatabase.defaultURL()).loadTxtTocRules()
            let enabled = ((configured?.isEmpty == false ? configured : nil) ?? TxtTocRuleDefaults.load()).filter(\.enable)
            let service = LocalBookService(tocRules: enabled)
            let initial: Book
            if let existing {
                initial = existing
            } else if let file {
                let copied = try await library.localFiles.stageImport(from: file.url)
                if Task.isCancelled {
                    try? await library.localFiles.finishImport(copied, keepingBook: false)
                    return
                }
                staged = copied
                initial = try await Task.detached(priority: .userInitiated) {
                    try service.openTextFile(at: copied.staged).book
                }.value
            } else { return }
            let count = try await Task.detached(priority: .userInitiated) {
                try service.chapterRuleCounts(book: initial, rules: enabled)
            }.value
            try Task.checkCancellation()
            let automatic = enabled.filter { count[$0.id, default: 0] > 0 }
            let choice: String
            if initial.tocUrl == LocalBookService.lengthBasedTOC || automatic.isEmpty {
                choice = LocalBookService.lengthBasedTOC
            } else if let rule = automatic.first(where: { storedRule($0) == initial.tocUrl }) ?? automatic.max(by: {
                count[$0.id, default: 0] < count[$1.id, default: 0]
            }) {
                choice = storedRule(rule)
            } else { choice = LocalBookService.lengthBasedTOC }
            rules = enabled
            counts = count
            name = initial.name
            author = initial.author
            book = initial
            if mode == choice { await loadPreview() } else { mode = choice }
        } catch {
            preparing = false
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func loadPreview() async {
        guard let book else { return }
        let selected = mode
        preparing = true
        error = nil
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try LocalBookService().previewTextChapters(book: book, mode: selected)
            }.value
            guard !Task.isCancelled, selected == mode else { return }
            report = result
        } catch {
            guard !Task.isCancelled, selected == mode else { return }
            self.error = error.localizedDescription
        }
        preparing = false
    }

    private func save() async {
        guard var report, report.book.tocUrl == mode, !saving else { return }
        saving = true
        let background = AppBackgroundTask(name: "legado-import")
        defer { saving = false; background.end() }
        report.book.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        report.book.author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let existing {
                let next = report
                let active = currentChapter
                report.book = try await Task.detached(priority: .userInitiated) {
                    let service = LocalBookService()
                    let prior = try active ?? service.loadChapters(book: existing).chapters.first { $0.index == existing.durChapterIndex }
                    return try service.remapTextProgress(from: existing, oldChapter: prior, to: next)
                }.value
            }
            let saved = try await library.saveLocalBook(report.book, staged: staged)
            staged = nil
            let chapters = report.chapters.map { chapter -> BookChapter in
                var chapter = chapter
                chapter.bookUrl = saved.bookUrl
                chapter.baseUrl = saved.bookUrl
                return chapter
            }
            onApply(saved, chapters)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            library.clearError()
        }
    }
}

struct RechapterMenu: View {
    let book: Book
    let currentChapter: BookChapter?
    let onApply: (Book, [BookChapter]) -> Void
    @State private var showsPreview = false

    var body: some View {
        Menu {
            Button("重新分章", systemImage: "list.number") { showsPreview = true }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 40, height: 40)
        }
        .accessibilityLabel("目录更多操作")
        .sheet(isPresented: $showsPreview) {
            TXTChapterPreviewView(existing: book, currentChapter: currentChapter, onApply: onApply)
        }
    }
}
