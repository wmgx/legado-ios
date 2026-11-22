import SwiftUI
import UIKit

enum ReaderNightMode: String, CaseIterable {
    case system, scheduled, manual

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .scheduled: "定时"
        case .manual: "手动"
        }
    }

    static func isNight(at date: Date, start: Int, end: Int) -> Bool {
        let calendar = Calendar.current
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return start <= end ? (start..<end).contains(minute) : minute >= start || minute < end
    }
}

struct ReaderNightPreferences: DynamicProperty {
    @AppStorage("readerNightMode") var mode = ReaderNightMode.manual
    @AppStorage("readerNightStart") var start = 22 * 60
    @AppStorage("readerNightEnd") var end = 7 * 60
    @AppStorage("readerLastLight") var lastLight = "beigePaper"
    @AppStorage("readerLastDark") var lastDark = "pureBlack"
    @State var clock = Date()
}

extension ReaderView {
    var nightModeMenu: some View {
        Menu {
            Picker("夜间切换", selection: night.$mode) {
                ForEach(ReaderNightMode.allCases, id: \.self) { mode in
                    Text(mode == .scheduled ? "定时（\(nightTime(night.start))–\(nightTime(night.end))）" : mode.title).tag(mode)
                }
            }
        } label: {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 17))
                .foregroundStyle(night.mode == .manual ? Color.primary : Color.accentColor)
                .frame(width: 36, height: 36)
                .background(.primary.opacity(0.08), in: Circle())
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("夜间切换")
    }

    private func nightTime(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    var readerHasInputPanel: Bool {
        showsStyleControls || showsAutoReadControls || showsTableOfContents || showsBookmarks
            || showsContentSearch || showsContentEditor || sourceSwitchBook != nil || illustrationChapter != nil
            || showsDownloads || showsReplaceRules || showsSpeechSettings || showsClickActionSettings
            || showsSpeechTimer || showsCustomSpeechTimer || showsSpeechRate || selectionRule != nil
            || showsBackgroundPicker || showsFontImporter || showsParagraphPlayback
    }

    func escapeReaderPanel() -> Bool {
        if showsClickActionSettings { showsClickActionSettings = false }
        else if showsStyleControls { showsStyleControls = false }
        else if showsTableOfContents { closeTableOfContents() }
        else if showsBookmarks { showsBookmarks = false }
        else if showsContentSearch { showsContentSearch = false }
        else if showsAutoReadControls { showsAutoReadControls = false }
        else if showsSpeechSettings { showsSpeechSettings = false }
        else if showsSpeechTimer { showsSpeechTimer = false }
        else if showsCustomSpeechTimer { showsCustomSpeechTimer = false }
        else if showsSpeechRate { showsSpeechRate = false }
        else if showsParagraphPlayback { showsParagraphPlayback = false }
        else if showsReaderMenu { showsReaderMenu = false }
        else { return false }
        return true
    }
}

@MainActor
final class ReaderInputActions {
    var pageAnchor: (() -> ReaderViewportAnchor?)?
    var completeScrollAnchor: (() -> ReaderViewportAnchor?)?
    var autoReadEntry: ReaderViewportAnchor?
    var turnPage: ((Int) -> Bool)?
    var scrollScreen: ((Int) -> Bool)?
}

@MainActor
private final class ReaderRestClock {
    static let shared = ReaderRestClock()
    var interval = 0
    var seconds: TimeInterval = 0
    var lastActivity = Date.distantPast
    var leftAt: Date?

    func enter(at now: Date, interval: Int) {
        if self.interval != interval || leftAt.map({ now.timeIntervalSince($0) >= 300 }) == true {
            seconds = 0
            lastActivity = .distantPast
        }
        self.interval = interval
        leftAt = nil
    }
}

struct ReaderInteractionLayer: ViewModifier {
    let reader: ReaderView
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("readerRestMinutes") private var restMinutes = 0
    private let clock = ReaderRestClock.shared

    func body(content: Content) -> some View {
        content
            .background {
                if !reader.isStylePreview {
                    ReaderKeyboard(reader: reader).frame(width: 0, height: 0)
                }
            }
            .task(id: "\(scenePhase)-\(restMinutes)") {
                guard !reader.isStylePreview, scenePhase == .active else { return }
                let now = Date()
                clock.enter(at: now, interval: restMinutes)
                guard restMinutes > 0 else { return }
                var lastTick = now
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    let tickTime = Date()
                    tick(from: lastTick, through: tickTime)
                    lastTick = tickTime
                }
            }
            .onChange(of: reader.readerPosition) { _ in noteActivity() }
            .onChange(of: reader.model.currentIndex) { _ in noteActivity() }
            .onChange(of: scenePhase) { value in
                if value == .background, !reader.isStylePreview { clock.leftAt = Date() }
            }
            .onDisappear {
                if !reader.isStylePreview { clock.leftAt = Date() }
            }
    }

    private func noteActivity() {
        guard !reader.isStylePreview, scenePhase == .active else { return }
        clock.lastActivity = Date()
    }

    private func tick(from lastTick: Date, through now: Date) {
        if reader.speech.isSpeaking && !reader.speech.isPaused { clock.lastActivity = now }
        let validUntil = clock.lastActivity.addingTimeInterval(180)
        clock.seconds += max(0, min(now, validUntil).timeIntervalSince(lastTick))
        guard clock.seconds >= Double(restMinutes * 60) else { return }
        clock.seconds = 0
        DiagnosticLog.shared.record(.info, category: "reader", message: "已连续阅读 \(restMinutes) 分钟，休息一下吧")
        Toast.show("已连续阅读 \(restMinutes) 分钟，休息一下吧", kind: .information,
                   icon: "cup.and.saucer.fill", seconds: 4)
    }
}

private struct ReaderKeyboard: UIViewRepresentable {
    let reader: ReaderView

    func makeUIView(context: Context) -> Target { Target() }

    func updateUIView(_ view: Target, context: Context) {
        let hasPanel = reader.readerHasInputPanel
        view.reader = reader
        if view.hadPanel != hasPanel || view.hadMenu != reader.showsReaderMenu {
            view.hadPanel = hasPanel
            view.hadMenu = reader.showsReaderMenu
            view.activate()
        }
    }

    final class Target: UIView {
        var reader: ReaderView?
        var hadPanel: Bool?
        var hadMenu: Bool?
        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            activate()
        }

        func activate() {
            guard !isFirstResponder else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.isKeyWindow,
                      self.reader?.readerHasInputPanel == false, !self.isFirstResponder else { return }
                self.becomeFirstResponder()
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            guard let reader else { return nil }
            let keys: [(String, UIKeyModifierFlags)] = reader.readerHasInputPanel
                ? [(UIKeyCommand.inputEscape, UIKeyModifierFlags(rawValue: 0))]
                : [
                    (UIKeyCommand.inputLeftArrow, UIKeyModifierFlags(rawValue: 0)), (UIKeyCommand.inputRightArrow, UIKeyModifierFlags(rawValue: 0)),
                    (UIKeyCommand.inputUpArrow, UIKeyModifierFlags(rawValue: 0)), (UIKeyCommand.inputDownArrow, UIKeyModifierFlags(rawValue: 0)),
                    (UIKeyCommand.inputPageUp, UIKeyModifierFlags(rawValue: 0)), (UIKeyCommand.inputPageDown, UIKeyModifierFlags(rawValue: 0)),
                    (" ", UIKeyModifierFlags(rawValue: 0)), (" ", .shift), ("[", .command), ("]", .command),
                    ("m", UIKeyModifierFlags(rawValue: 0)), (UIKeyCommand.inputEscape, UIKeyModifierFlags(rawValue: 0))
                ]
            return keys.map { key, modifiers in
                let command = UIKeyCommand(input: key, modifierFlags: modifiers, action: #selector(handle(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func handle(_ command: UIKeyCommand) {
            guard let reader, let key = command.input else { return }
            if key == UIKeyCommand.inputEscape { _ = reader.escapeReaderPanel(); return }
            guard !reader.readerHasInputPanel else { return }
            switch key {
            case "m": reader.showsReaderMenu.toggle()
            case "[": reader.moveChapter(-1)
            case "]": reader.moveChapter(1)
            default:
                let backwards = key == UIKeyCommand.inputLeftArrow || key == UIKeyCommand.inputUpArrow
                    || key == UIKeyCommand.inputPageUp || command.modifierFlags.contains(.shift)
                let direction = backwards ? -1 : 1
                if reader.usesContinuousReader {
                    _ = reader.inputActions.scrollScreen?(direction)
                } else {
                    _ = reader.inputActions.turnPage?(direction)
                }
            }
        }
    }
}

struct ReaderPinch: ViewModifier {
    let reader: ReaderView
    @State private var preview: Int?
    @State private var origin: (chapter: Int, position: Int)?
    @State private var lastScale: CGFloat = 1
    @State private var hideTask: Task<Void, Never>?
    @GestureState private var pinching = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                MagnificationGesture(minimumScaleDelta: 0.01)
                    .updating($pinching) { _, active, _ in active = true }
                    .onChanged { scale in
                        guard !reader.readerHasInputPanel, !reader.readerMenuVisible else { return }
                        if origin == nil {
                            hideTask?.cancel()
                            origin = (reader.model.currentIndex, reader.readerPosition)
                            lastScale = 1
                            preview = Int(reader.fontSize.rounded())
                        }
                        guard let preview else { return }
                        let ratio = scale / lastScale
                        guard ratio.isFinite, ratio > 0, ratio >= 1.08 || ratio <= 0.92 else { return }
                        let factor: CGFloat = ratio >= 1.08 ? 1.08 : 0.92
                        let steps = max(1, min(Int(log(Double(ratio)) / log(Double(factor))), 45))
                        let next = min(max(preview + (ratio >= 1.08 ? steps : -steps), 5), 50)
                        lastScale *= pow(factor, CGFloat(steps))
                        let feedback = UIImpactFeedbackGenerator(style: .light)
                        for _ in 0..<abs(next - preview) { feedback.impactOccurred() }
                        self.preview = next
                    }
                    .onEnded { _ in
                        if let origin, let preview, Double(preview) != reader.fontSize {
                            let position = origin.chapter == reader.model.currentIndex ? origin.position : reader.readerPosition
                            reader.quickFontAnchor = position
                            if reader.usesContinuousReader { reader.readerJumpPosition = position }
                            reader.fontSize = Double(preview)
                        }
                        finish()
                    }
            )
            .onChange(of: pinching) { active in
                if !active, origin != nil {
                    Task { @MainActor in if !pinching, origin != nil { finish() } }
                }
            }
            .overlay {
                if let preview {
                    GeometryReader { geometry in
                        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                            .flatMap(\.windows).first(where: \.isKeyWindow)
                        let frame = geometry.frame(in: .global)
                        ToastLabel(message: "字号 \(preview)", kind: .information, showsIcon: false)
                            .position(x: window.map { $0.bounds.midX - frame.minX } ?? geometry.size.width / 2,
                                      y: window.map { $0.bounds.midY - frame.minY } ?? geometry.size.height / 2)
                    }
                    .allowsHitTesting(false)
                }
            }
    }

    private func finish() {
        origin = nil
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled { preview = nil }
        }
    }
}
