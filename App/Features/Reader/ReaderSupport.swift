import SwiftUI
import UIKit

struct ReaderOpeningSurface<Content: View>: View {
    let book: Book
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("readerTheme") private var readerTheme = ReaderStylePreset.defaultTheme.id
    @AppStorage("themeMode") private var themeMode = "0"

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { openingBackground.ignoresSafeArea(.container) }
            .readingTabBarHidden()
    }

    private var openingBackground: Color {
        if book.origin == "local", URL(string: book.bookUrl)?.pathExtension.lowercased() == "epub" {
            return Color(uiColor: .systemBackground)
        }
        let style = ReaderStylePreset.resolve(readerTheme, themeMode: themeMode, colorScheme: colorScheme)
        return Color(uiColor: style.background)
    }
}

struct ReaderInteractivePopEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.enableInteractivePopIfAvailable()
    }

    static func dismantleUIViewController(_ uiViewController: Controller, coordinator: Void) {
        uiViewController.restoreInteractivePopDelegate()
    }

    final class Controller: UIViewController {
        private weak var popGesture: UIGestureRecognizer?
        private var previousDelegate: (any UIGestureRecognizerDelegate)?
        private var releasedDelegate = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enableInteractivePopIfAvailable()
        }

        func enableInteractivePopIfAvailable() {
            guard let navigationController,
                  navigationController.viewControllers.count > 1,
                  let gesture = navigationController.interactivePopGestureRecognizer else { return }
            if gesture.delegate != nil {
                previousDelegate = gesture.delegate
                gesture.delegate = nil
                releasedDelegate = true
            }
            gesture.isEnabled = true
            popGesture = gesture
        }

        func restoreInteractivePopDelegate() {
            guard releasedDelegate, let popGesture, popGesture.delegate == nil else { return }
            popGesture.delegate = previousDelegate
            previousDelegate = nil
            releasedDelegate = false
        }

    }
}

struct ReaderMenuDismissShape: Shape {
    var leadingExclusion: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: min(max(leadingExclusion, 0), rect.width),
            y: 0,
            width: max(rect.width - leadingExclusion, 0),
            height: rect.height
        ))
    }
}

@MainActor enum ReaderScreenOrientation {
    static private(set) var supportedOrientations: UIInterfaceOrientationMask = .allButUpsideDown

    static func apply(_ value: String) {
        let mask: UIInterfaceOrientationMask = switch value {
        case "1": .portrait
        case "2": .landscape
        case "3": .all
        case "4": .portraitUpsideDown
        case "5": .landscapeLeft
        default: .allButUpsideDown
        }
        supportedOrientations = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    static func restoreApplicationDefault() { apply("0") }
}

// Shared by text reading, EPUB and every settings panel that adjusts a scalar.
struct ReadingSliderPreview {
    let id: String
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double?
    let format: (Double) -> String
    var capsule = false
    var displayValue: Double

    func withCapsule() -> Self {
        var copy = self
        copy.capsule = true
        return copy
    }

    init(id: String, title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double?, format: @escaping (Double) -> String) {
        self.id = id
        self.title = title
        self.value = value
        self.range = range
        self.step = step
        self.format = format
        displayValue = value.wrappedValue
    }
}

struct ReadingSearchExitButton: View {
    @Environment(\.dismissSearch) private var dismissSearch
    let action: () -> Void

    var body: some View {
        Button("定位当前章节", systemImage: "location") {
            dismissSearch()
            action()
        }
    }
}

struct ReadingSliderRow: View {
    let preview: ReadingSliderPreview
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onValueChanged: (Double) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 12) {
            Text(preview.title)
                .font(.system(size: 15))
                .frame(minWidth: 42, alignment: .leading)
            ReadingSliderControl(preview: preview, onEditingChanged: onEditingChanged, onValueChanged: onValueChanged)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    if preview.capsule {
                        ReaderCapsuleTrack(fraction: (preview.displayValue - preview.range.lowerBound)
                            / (preview.range.upperBound - preview.range.lowerBound))
                    }
                }
            Text(preview.format(preview.displayValue))
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(preview.id == "speech.rate" ? "speech.rateValue" : preview.id + ".value")
                .fixedSize()
                .frame(minWidth: 40, alignment: .trailing)
        }
        .frame(minHeight: preview.capsule ? 48 : 44)
    }

}

private struct ReadingSliderControl: UIViewRepresentable {
    let preview: ReadingSliderPreview
    let onEditingChanged: (Bool) -> Void
    let onValueChanged: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider(frame: .zero)
        if preview.capsule {
            let transparentThumb = UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28)).image { _ in }
            slider.setThumbImage(transparentThumb, for: .normal)
            slider.minimumTrackTintColor = .clear
            slider.maximumTrackTintColor = .clear
        }
        slider.addTarget(context.coordinator, action: #selector(Coordinator.begin(_:)), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.change(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.end(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = Float(preview.range.lowerBound)
        slider.maximumValue = Float(preview.range.upperBound)
        if !slider.isTracking { slider.value = Float(preview.displayValue) }
        slider.accessibilityIdentifier = preview.id
        slider.accessibilityLabel = preview.id
        slider.accessibilityValue = preview.format(preview.displayValue)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: ReadingSliderControl
        private var editing = false

        init(parent: ReadingSliderControl) { self.parent = parent }

        @objc func begin(_ slider: UISlider) {
            guard !editing else { return }
            editing = true
            parent.onEditingChanged(true)
        }

        @objc func change(_ slider: UISlider) {
            let preview = parent.preview
            var value = Double(slider.value)
            if let step = preview.step, step > 0 {
                value = preview.range.lowerBound + ((value - preview.range.lowerBound) / step).rounded() * step
            }
            value = min(max(value, preview.range.lowerBound), preview.range.upperBound)
            preview.value.wrappedValue = value
            slider.value = Float(value)
            slider.accessibilityValue = preview.format(value)
            parent.onValueChanged(value)
        }

        @objc func end(_ slider: UISlider) {
            change(slider)
            guard editing else { return }
            editing = false
            parent.onEditingChanged(false)
        }
    }
}

struct ReadingPreviewSlider: View {
    let title: String
    let id: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double? = nil
    let format: (Double) -> String
    @Binding var activeSlider: ReadingSliderPreview?
    var onEditingChanged: (Bool) -> Void = { _ in }
    var capsule = false

    var body: some View {
        var preview = ReadingSliderPreview(id: id, title: title, value: value, range: range, step: step, format: format)
        preview.capsule = capsule
        return ReadingSliderRow(preview: preview, onEditingChanged: { editing in
            if editing {
                activeSlider = preview
            } else if activeSlider?.id == id {
                activeSlider = nil
            }
            onEditingChanged(editing)
        }, onValueChanged: { newValue in
            guard var active = activeSlider, active.id == id else { return }
            active.displayValue = newValue
            activeSlider = active
        })
        .anchorPreference(key: ReadingSliderAnchorKey.self, value: .bounds) { [id: $0] }
    }
}

struct ReadingSliderPreviewLayer: ViewModifier {
    let preview: ReadingSliderPreview?
    var bottomClearance: CGFloat = 0
    var background = Color(uiColor: .secondarySystemGroupedBackground)

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(ReadingSliderAnchorKey.self) { anchors in
            GeometryReader { geometry in
                if let preview, let anchor = anchors[preview.id] {
                    let rect = geometry[anchor]
                    let lastCenter = geometry.size.height - bottomClearance - rect.height / 2 - 10
                    ReadingSliderRow(preview: preview)
                        .background {
                            RoundedRectangle(cornerRadius: 12).fill(background).padding(-8)
                        }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: bottomClearance > 0 ? min(rect.midY, lastCenter) : rect.midY)
                        .accessibilityHidden(true)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

struct ReadingPreviewPanel<Content: View>: View {
    @Binding var activeSlider: ReadingSliderPreview?
    var expanded = false
    var bottomAnchored = false
    var sliderBottomClearance: CGFloat = 0
    let dismiss: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let panelHeight = min(max(geometry.size.height * (bottomAnchored ? 0.55 : (expanded ? 0.70 : 0.32)), 280), expanded ? 680 : 320)
            let outline = ReadingPanelOutline(bottomAnchored: bottomAnchored)
            ZStack(alignment: bottomAnchored ? .bottom : .center) {
                Color.black.opacity(activeSlider == nil ? (bottomAnchored ? 0.18 : 0.28) : 0)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismiss)
                content()
                    .frame(maxWidth: bottomAnchored ? 760 : 640)
                    .frame(height: panelHeight)
                    .clipShape(outline)
                    .background {
                        outline.fill(Color(uiColor: .systemGroupedBackground))
                            .overlay { outline.stroke(ReadingTheme.separator, lineWidth: 1) }
                            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
                            .ignoresSafeArea(.container, edges: bottomAnchored ? .bottom : [])
                    }
                    .padding(.horizontal, bottomAnchored ? 0 : 16)
                    // UIKit stops hit testing below 0.01, which can cancel the
                    // slider before it delivers its end-of-drag callback.
                    .opacity(activeSlider == nil ? 1 : 0.02)
            }
            .modifier(ReadingSliderPreviewLayer(preview: activeSlider, bottomClearance: sliderBottomClearance))
        }
    }
}

struct ReadingPanelOutline: Shape {
    var bottomAnchored: Bool
    var radius: CGFloat = 20
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: bottomAnchored ? [.topLeft, .topRight] : .allCorners,
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

private struct ReadingSliderAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ReaderTapZoneEditor: View {
    @Binding var x1: Double
    @Binding var x2: Double
    @Binding var y1: Double
    @Binding var y2: Double
    let actions: [Int]
    let choices: [(Int, String)]
    let background: Color
    let foreground: Color
    let actionBinding: (Int) -> Binding<Int>

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                ForEach(0..<9, id: \.self) { index in region(index, size: geometry.size) }
                verticalDivider($x1, minimum: 0.12, maximum: x2 - 0.12, size: geometry.size, label: "左侧分界线")
                verticalDivider($x2, minimum: x1 + 0.12, maximum: 0.88, size: geometry.size, label: "右侧分界线")
                horizontalDivider($y1, minimum: 0.12, maximum: y2 - 0.12, size: geometry.size, label: "上方分界线")
                horizontalDivider($y2, minimum: y1 + 0.12, maximum: min(0.88, 1 - 60 / Double(max(geometry.size.height, 1))), size: geometry.size, label: "下方分界线")

            }
            .coordinateSpace(name: "reader-tap-zones")
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("reader.tapZoneEditor")
    }

    private func region(_ index: Int, size: CGSize) -> some View {
        let xs = [0, x1, x2, 1], ys = [0, y1, y2, 1]
        let column = index % 3, row = index / 3
        let width = size.width * (xs[column + 1] - xs[column])
        let height = size.height * (ys[row + 1] - ys[row])
        let title = ["左上", "上中", "右上", "左中", "中央", "右中", "左下", "下中", "右下"][index]
        let action = index == 4 ? "菜单（固定）" : choices.first(where: { $0.0 == actions[index] })?.1 ?? "无动作"
        return Menu {
            Picker("\(title)动作", selection: actionBinding(index)) {
                ForEach(choices, id: \.0) { choice in Text(choice.1).tag(choice.0) }
            }
        } label: {
            VStack(spacing: 4) {
                Text(title).font(.caption)
                Text(action).font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(foreground)
            .background(background.opacity(0.86), in: Capsule())
            .frame(width: max(width, 1), height: max(height, 1))
            .background(Color.accentColor.opacity(index == 4 ? 0.14 : 0.08))
            .overlay { Rectangle().strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 0.5) }
        }
        .buttonStyle(.plain).disabled(index == 4)
        .position(x: size.width * xs[column] + width / 2, y: size.height * ys[row] + height / 2)
        .accessibilityLabel("\(title)：\(action)")
    }

    private func verticalDivider(_ value: Binding<Double>, minimum: Double, maximum: Double, size: CGSize, label: String) -> some View {
        ZStack {
            Rectangle().fill(Color.accentColor.opacity(0.8)).frame(width: 2)
            Image(systemName: "arrow.left.and.right").font(.caption.bold()).padding(8).background(.regularMaterial, in: Capsule())
        }
        .frame(width: 28, height: size.height).contentShape(Rectangle())
        .position(x: size.width * value.wrappedValue, y: size.height / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("reader-tap-zones")).onChanged {
            value.wrappedValue = min(max(Double($0.location.x / max(size.width, 1)), minimum), maximum)
        })
        .accessibilityLabel(label)
        .accessibilityAdjustableAction { direction in
            value.wrappedValue = min(max(value.wrappedValue + (direction == .increment ? 0.02 : -0.02), minimum), maximum)
        }
    }

    private func horizontalDivider(_ value: Binding<Double>, minimum: Double, maximum: Double, size: CGSize, label: String) -> some View {
        ZStack {
            Rectangle().fill(Color.accentColor.opacity(0.8)).frame(height: 2)
            Image(systemName: "arrow.up.and.down").font(.caption.bold()).padding(8).background(.regularMaterial, in: Capsule())
        }
        .frame(width: size.width, height: 28).contentShape(Rectangle())
        .position(x: size.width / 2, y: size.height * value.wrappedValue)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("reader-tap-zones")).onChanged {
            value.wrappedValue = min(max(Double($0.location.y / max(size.height, 1)), minimum), maximum)
        })
        .accessibilityLabel(label)
        .accessibilityAdjustableAction { direction in
            value.wrappedValue = min(max(value.wrappedValue + (direction == .increment ? 0.02 : -0.02), minimum), maximum)
        }
    }
}

struct ReaderChromePanel<Content: View>: View {
    let background: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        let outline = ReadingPanelOutline(bottomAnchored: true, radius: 16)
        content()
            .frame(maxWidth: 760)
            .foregroundStyle(.primary)
            .clipShape(outline)
            .background(alignment: .bottom) {
                outline.fill(background).ignoresSafeArea(.container, edges: .bottom)
            }
            .contentShape(outline)
    }
}

struct ReaderSettingsHeader: View {
    let title: String
    let back: () -> Void
    let reset: () -> Void
    @State private var confirmsReset = false

    var body: some View {
        HStack {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            Spacer()
            Button("重置") { confirmsReset = true }
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .buttonStyle(.plain)
        }
        .overlay {
            Text(title).font(.system(size: 17, weight: .semibold)).allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(height: 44)
        .accessibilityElement(children: .contain)
        .confirmationDialog("重置\(title)？", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("重置", role: .destructive, action: reset)
        }
    }
}

struct ReaderSettingsGroup<Content: View>: View {
    let title: String
    var footer: String? = nil
    var footerLineLimit: Int? = 1
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0, content: content)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            if let footer {
                Text(footer).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(footerLineLimit)
            }
        }
    }
}

struct ReaderSettingsDisclosure<Content: View>: View {
    let title: String
    var isExpanded: Binding<Bool>? = nil
    @ViewBuilder let content: () -> Content
    @State private var expanded = false

    var body: some View {
        let state = isExpanded ?? $expanded
        Button {
            state.wrappedValue.toggle()
        } label: {
            ReaderSettingsNavigationLabel(title: title, symbol: state.wrappedValue ? "chevron.down" : "chevron.right")
                .readerSettingsRow().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(state.wrappedValue ? "已展开" : "已折叠")
        if state.wrappedValue { content() }
    }
}

struct ReaderSettingsNavigationLabel: View {
    let title: String
    var value: String? = nil
    var symbol = "chevron.right"

    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            if let value {
                Text(value).font(.system(size: 13)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func readerSettingsRow() -> some View {
        font(.system(size: 15))
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .overlay(alignment: .bottom) {
                Rectangle().fill(.primary.opacity(0.08)).frame(height: 0.5)
                    .padding(.leading, 16).allowsHitTesting(false)
            }
    }
}

struct ReaderSettingsChoice<Value: Hashable>: View {
    let title: String
    let selection: Binding<Value>
    let options: [(Value, String)]

    var body: some View {
        HStack(spacing: 12) {
            Text(title).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            if options.count <= 5 {
                picker.pickerStyle(.segmented).frame(height: 36)
                    .frame(maxWidth: CGFloat(options.count) * 68)
            } else {
                Menu {
                    picker
                } label: {
                    HStack(spacing: 6) {
                        Text(options.first { $0.0 == selection.wrappedValue }?.1 ?? "选择").lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(options.first { $0.0 == selection.wrappedValue }?.1 ?? "")
            }
        }
        .readerSettingsRow()
    }

    private var picker: some View {
        Picker(title, selection: selection) {
            ForEach(options, id: \.0) { item in Text(item.1).tag(item.0) }
        }
    }
}

struct ReaderCapsuleTrack: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - 28, 1)
            let offset = min(max(fraction, 0), 1) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.10))
                Capsule().fill(.primary.opacity(0.25)).frame(width: offset + 28)
                Circle().fill(.white).frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1).offset(x: offset)
            }
        }
        .frame(height: 32)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
