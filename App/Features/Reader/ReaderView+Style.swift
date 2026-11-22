import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 自动阅读控制、阅读设置面板与点击区域
extension ReaderView {
    var headerVisible: Bool {
        switch headerMode {
        case 1: true
        case 2: false
        default: hideStatusBar
        }
    }

    var footerVisible: Bool { footerMode == 0 }

    var readerFloatingBottomInset: CGFloat {
        footerVisible ? footerRowHeight + footerPaddingBottom + 12 : 16
    }

    var footerSliderClearance: CGFloat {
        guard footerVisible, activeSlider?.id.hasPrefix("页脚") == true else { return 0 }
        return footerPaddingBottom + ceil(UIFont.systemFont(ofSize: 12).lineHeight)
    }


    var autoReadControls: some View {
        ReaderChromePanel(background: readerChromeBackground) {
            VStack(spacing: 10) {
                ReaderSettingsHeader(title: "自动阅读", back: {
                    showsAutoReadControls = false
                }, reset: { autoReadSpeed = 10 })
                ReaderSettingsGroup(title: themeMode == "3" ? "翻页速度" : "滚动速度") {
                    let preview = ReadingSliderPreview(id: "自动翻页速度", title: "每屏",
                        value: Binding(get: { Double(autoReadSpeed) }, set: { autoReadSpeed = Int($0.rounded()) }),
                        range: 1...120, step: 1, format: { "\(Int($0)) 秒" })
                    ReadingSliderRow(preview: preview.withCapsule()).readerSettingsRow()
                }
                HStack(spacing: 12) {
                    Button {
                        if isAutoReading { isAutoReading = false } else { startAutoReading() }
                    } label: {
                        Label(isAutoReading ? "暂停" : "开始", systemImage: isAutoReading ? "pause.fill" : "play.fill")
                            .labelStyle(.titleAndIcon).fixedSize()
                    }
                    .accessibilityIdentifier("reader.autoToggle")
                    Button(role: .destructive) {
                        isAutoReading = false
                        showsAutoReadControls = false
                    } label: {
                        Label("停止", systemImage: "stop.fill").labelStyle(.titleAndIcon).fixedSize()
                    }
                    .accessibilityIdentifier("reader.autoStop")
                    Button {
                        showsStyleControls = true
                    } label: {
                        Label("设置", systemImage: "gearshape")
                            .labelStyle(.titleAndIcon).fixedSize()
                    }
                    .accessibilityIdentifier("reader.autoSettings")
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 48)
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.autoControls")
    }

    struct ReturnPoint {
        let chapter: Int
        let position: Int
    }

    var readerStylePanel: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { if isStylePreview { dismiss() } else { showsStyleControls = false } }
                    .accessibilityHidden(true)
                ReaderChromePanel(background: readerChromeBackground.opacity(stylePanelOpacity)) {
                    styleControls
                }
                .frame(height: min(max(geometry.size.height * 0.65, 240), min(geometry.size.height, 650)))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .modifier(ReadingSliderPreviewLayer(preview: activeSlider, bottomClearance: footerSliderClearance,
                                                background: readerChromeBackground))
        }
    }

    private var stylePanelOpacity: Double {
        activeSlider == nil ? 1 : (styleSection == 0 ? 0.40 : 0.02)
    }

    struct StyleDisclosures {
        var font = false
        var header = false
        var footer = false
    }

    private var tipPreviewHeight: CGFloat { 96 }

    var styleControls: some View {
        VStack(spacing: 8) {
            ReaderSettingsHeader(title: "更多设置", back: { showsMoreStyleControls = false },
                                 reset: restoreCurrentStyleDefaults)
                .padding(.horizontal, 16).opacity(stylePanelOpacity)
            VStack(spacing: 0) {
                Picker("样式分类", selection: $styleSection) {
                    Text("文字").tag(0)
                    Text("布局").tag(1)
                    Text("外观").tag(2)
                    Text("翻页").tag(3)
                }
                .pickerStyle(.segmented)
                .frame(height: 36)
                .padding(.horizontal, 16)
                .opacity(stylePanelOpacity)
                .accessibilityIdentifier("reader.style.categories")
                .onChange(of: styleSection) { _ in activeSlider = nil }
                if styleSection == 1 {
                    let visible = disclosures.header || disclosures.footer
                    ZStack(alignment: .top) {
                        if visible {
                            readerTipPreview
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                                .transition(.opacity)
                        }
                    }
                    .frame(height: visible ? tipPreviewHeight + 8 : 0, alignment: .top)
                    .clipped()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch styleSection {
                    case 0: typographyStyleSections
                    case 1: marginStyleSections
                    case 2: screenStyleSection
                    default: otherStyleSections
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .opacity(stylePanelOpacity)
            .accessibilityIdentifier("reader.settingsForm")
            .id(styleSection)
        }
        .toggleStyle(SwitchToggleStyle(tint: .accentColor))
        .fileImporter(
            isPresented: $showsFontImporter,
            allowedContentTypes: [.font, .data],
            allowsMultipleSelection: false
        ) { result in
            do {
                guard let source = try result.get().first else { return }
                fontPath = try ReaderFontStore.install(from: source)
                DiagnosticLog.shared.record(category: "阅读设置", message: "字体已导入")
                Toast.show("字体已导入")
            } catch {
                Toast.reportFailure("字体导入失败", category: "阅读设置", subject: "字体", reason: error.localizedDescription)
            }
        }
    }

    func restoreCurrentStyleDefaults() {
        activeSlider = nil
        switch styleSection {
        case 0:
            fontSize = 20
            letterSpacing = 0.1
            lineSpacing = 12
            paragraphSpacing = 2
            paragraphIndent = "　　"
            editsParagraphIndent = false
            fullJustify = true
            fontWeight = 0
            fontPath = ""
            titleMode = 0
            titleSize = 0
            titleTopSpacing = 0
            titleBottomSpacing = 24
            underlineMode = 0
        case 1:
            paddingLeft = 16
            paddingRight = 16
            paddingTop = 6
            paddingBottom = 6
            headerPaddingLeft = 16
            headerPaddingRight = 16
            headerPaddingTop = 0
            headerPaddingBottom = 0
            footerPaddingLeft = 16
            footerPaddingRight = 16
            footerPaddingTop = 6
            footerPaddingBottom = 6
            headerMode = 0
            footerMode = 0
            showHeaderLine = false
            showFooterLine = true
            tipHeaderLeft = 2
            tipHeaderMiddle = 0
            tipHeaderRight = 3
            tipFooterLeft = 1
            tipFooterMiddle = 0
            tipFooterRight = 6
        case 2:
            theme = ReaderStylePreset.defaultTheme.id
            readerPaper = .none
            screenOrientation = "0"
            keepScreenOn = false
            hideHomeIndicator = false
            hideStatusBar = false
        default:
            pageAnimation = 0
            scrollsToTop = false
        }
    }

    @ViewBuilder var typographyStyleSections: some View {
        ReaderSettingsGroup(title: "字号与间距") {
            valueSlider("字号", value: $fontSize, range: 5...50, format: { "\(Int($0))" })
            valueSlider("行间距", value: $lineSpacing, range: 0...50, format: { "\(Int($0))" })
        }
        ReaderSettingsGroup(title: "字体与段落", footer: "字间距按字号百分比调整，行距与段距以 pt 计。") {
            ReaderSettingsDisclosure(title: "字体与段落", isExpanded: $disclosures.font) {
                valueSlider("字间距", value: $letterSpacing, range: -0.5...0.5, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" })
                valueSlider("段距", value: $paragraphSpacing, range: 0...50, format: { "\(Int($0)) pt" })
                ReaderSettingsChoice(title: "字重", selection: $fontWeight, options: [(0, "正常"), (1, "粗体"), (2, "细体")])
                ReaderSettingsChoice(title: "简繁转换", selection: Binding(get: { chineseConversion }, set: { value in
                    quickFontAnchor = readerPosition
                    chineseConversion = value
                    model.conversion = value
                    movePreview(to: readerPosition)
                }), options: [(0, "不转换"), (1, "繁转简"), (2, "简转繁")])
                ReaderSettingsChoice(title: "段首缩进", selection: Binding(
                    get: { editsParagraphIndent || !["", "　　"].contains(paragraphIndent) ? 2 : paragraphIndent.isEmpty ? 0 : 1 },
                    set: { value in
                        editsParagraphIndent = value == 2
                        if value == 0 { paragraphIndent = "" }
                        else if value == 1 { paragraphIndent = "　　" }
                    }
                ), options: [(0, "无"), (1, "两字"), (2, "自定义")])
                if editsParagraphIndent || !["", "　　"].contains(paragraphIndent) {
                    TextField("请输入缩进字符", text: $paragraphIndent)
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("段落缩进字符")
                        .readerSettingsRow()
                }
                Button {
                    showsFontImporter = true
                } label: {
                    ReaderSettingsNavigationLabel(title: fontPath.isEmpty ? "选择字体文件" : "更换字体文件")
                        .readerSettingsRow().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack {
                    Text("当前字体")
                    Spacer()
                    Text(fontPath.isEmpty ? "系统默认" : URL(fileURLWithPath: fontPath).lastPathComponent)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                .readerSettingsRow()
                if !fontPath.isEmpty {
                    Button("恢复默认字体", role: .destructive) { fontPath = "" }.readerSettingsRow()
                }
                ReaderSettingsChoice(title: "下划线", selection: $underlineMode, options: [(0, "关闭"), (1, "实线"), (2, "虚线")])
                Toggle("两端对齐", isOn: $fullJustify).readerSettingsRow()
            }
        }
        ReaderSettingsGroup(title: "章节标题") {
            ReaderSettingsDisclosure(title: "章节标题", isExpanded: Binding(get: { titlePreviewExpanded }, set: { expanded in
                titlePreviewExpanded = expanded
                if expanded { previewChapterStart() } else { endChapterPreview() }
            })) {
                ReaderSettingsChoice(title: "标题模式", selection: $titleMode, options: [(0, "左对齐"), (1, "居中"), (2, "隐藏")])
                valueSlider("标题字号增量", value: $titleSize, range: -10...30, format: { String(format: "%+.0f", $0) })
                valueSlider("标题上间距", value: $titleTopSpacing, range: 0...100, format: { "\(Int($0))" })
                valueSlider("标题下间距", value: $titleBottomSpacing, range: 0...100, format: { "\(Int($0))" })
            }
            .onChange(of: [Double(titleMode), titleSize, titleTopSpacing, titleBottomSpacing]) { _ in
                if titlePreviewExpanded { previewChapterStart() }
            }
        }
    }

    func movePreview(to position: Int) {
        readerJumpPosition = nil
        readerPosition = position
        let generation = model.chapterLoadGeneration
        DispatchQueue.main.async {
            guard generation == model.chapterLoadGeneration else { return }
            readerJumpPosition = position
        }
    }

    private func previewChapterStart() {
        guard pageAnimation == 3 ? readerPosition > 0 : currentPage > 1 else { return }
        if titlePreviewOrigin == nil {
            titlePreviewOrigin = ReturnPoint(chapter: model.currentIndex, position: readerPosition)
        }
        quickFontAnchor = 0
        movePreview(to: 0)
    }

    func endChapterPreview() {
        titlePreviewExpanded = false
        defer { titlePreviewOrigin = nil }
        guard let origin = titlePreviewOrigin, origin.chapter == model.currentIndex,
              pageAnimation == 3 ? readerPosition == 0 : currentPage == 1 else { return }
        quickFontAnchor = origin.position
        movePreview(to: origin.position)
    }

    @ViewBuilder var marginStyleSections: some View {
        ReaderSettingsGroup(title: "正文边距") {
            valueSlider("左右边距", value: Binding(get: { paddingLeft }, set: { value in
                paddingRight = min(max(paddingRight + value - paddingLeft, 0), 100)
                paddingLeft = value
            }), range: 0...100, marginID: "正文左边距", format: { "\(Int($0)) pt" })
            ReaderSettingsDisclosure(title: "分别调整四边") {
                valueSlider("左边距", value: $paddingLeft, range: 0...100, marginID: "正文左边距", format: { "\(Int($0)) pt" })
                valueSlider("右边距", value: $paddingRight, range: 0...100, marginID: "正文右边距", format: { "\(Int($0)) pt" })
                valueSlider("上边距", value: $paddingTop, range: 0...100, marginID: "正文上边距", format: { "\(Int($0)) pt" })
                valueSlider("下边距", value: $paddingBottom, range: 0...100, marginID: "正文下边距", format: { "\(Int($0)) pt" })
            }
        }
        ReaderSettingsGroup(title: "页眉页脚", footer: "页眉设为「自动」时，随状态栏显隐。") {
            ReaderSettingsDisclosure(title: "页眉", isExpanded: $disclosures.header.animation(.easeInOut(duration: 0.2))) {
                ReaderSettingsChoice(title: "页眉显示", selection: $headerMode, options: [(0, "自动"), (1, "显示"), (2, "隐藏")])
                if headerMode != 2 {
                    tipPicker("页眉左", selection: $tipHeaderLeft)
                    tipPicker("页眉中", selection: $tipHeaderMiddle)
                    tipPicker("页眉右", selection: $tipHeaderRight)
                    Toggle("页眉分隔线", isOn: $showHeaderLine).readerSettingsRow()
                    valueSlider("左边距", value: $headerPaddingLeft, range: 0...100, marginID: "页眉左边距", format: { "\(Int($0))" })
                    valueSlider("右边距", value: $headerPaddingRight, range: 0...100, marginID: "页眉右边距", format: { "\(Int($0))" })
                    valueSlider("上边距", value: $headerPaddingTop, range: 0...100, marginID: "页眉上边距", format: { "\(Int($0))" })
                    valueSlider("下边距", value: $headerPaddingBottom, range: 0...100, marginID: "页眉下边距", format: { "\(Int($0))" })
                }
            }
            ReaderSettingsDisclosure(title: "页脚", isExpanded: $disclosures.footer.animation(.easeInOut(duration: 0.2))) {
                ReaderSettingsChoice(title: "页脚显示", selection: $footerMode, options: [(0, "显示"), (1, "隐藏")])
                if footerMode != 1 {
                    tipPicker("页脚左", selection: $tipFooterLeft)
                    tipPicker("页脚中", selection: $tipFooterMiddle)
                    tipPicker("页脚右", selection: $tipFooterRight)
                    Toggle("页脚分隔线", isOn: $showFooterLine).readerSettingsRow()
                    valueSlider("左边距", value: $footerPaddingLeft, range: 0...100, marginID: "页脚左边距", format: { "\(Int($0))" })
                    valueSlider("右边距", value: $footerPaddingRight, range: 0...100, marginID: "页脚右边距", format: { "\(Int($0))" })
                    valueSlider("上边距", value: $footerPaddingTop, range: 0...100, marginID: "页脚上边距", format: { "\(Int($0))" })
                    valueSlider("下边距", value: $footerPaddingBottom, range: 0...100, marginID: "页脚下边距", format: { "\(Int($0))" })
                }
            }
        }
    }

    var readerTipPreview: some View {
        let header = [tipHeaderLeft, tipHeaderMiddle, tipHeaderRight]
        let footer = [tipFooterLeft, tipFooterMiddle, tipFooterRight]
        let shape = RoundedRectangle(cornerRadius: 12)
        return TimelineView(.periodic(from: .now, by: 30)) { context in
            GeometryReader { geometry in
                let width = max(geometry.size.width - 28, 0)
                let scale = min(width / max(UIScreen.main.bounds.width, 1), 0.75)
                let textScale = min(scale, 32 / max(2 * fontSize + lineSpacing, 1))
                let bodyWidth = max(width - (paddingLeft + paddingRight) * scale, 0)
                VStack(spacing: 0) {
                    readerTipPreviewRow(header, date: context.date, isHeader: true, scale: scale)
                    if headerVisible && showHeaderLine { readerTipPreviewDivider }
                    VStack(alignment: .leading, spacing: lineSpacing * textScale) {
                        ForEach(0..<2) { line in
                            Capsule().fill(foregroundColor.opacity(0.12))
                                .frame(width: bodyWidth * (line == 0 ? 1 : 0.6), height: max(3, fontSize * textScale * 0.62))
                        }
                    }
                    .padding(.leading, paddingLeft * scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    if footerVisible && showFooterLine { readerTipPreviewDivider }
                    readerTipPreviewRow(footer, date: context.date, isHeader: false, scale: scale)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("页眉页脚预览")
            .accessibilityValue([
                headerVisible ? header.map { readerTipText($0, date: context.date) }.filter { !$0.isEmpty }.joined(separator: "，") : "页眉已隐藏",
                footerVisible ? footer.map { readerTipText($0, date: context.date) }.filter { !$0.isEmpty }.joined(separator: "，") : "页脚已隐藏"
            ].filter { !$0.isEmpty }.joined(separator: "；"))
        }
        .frame(height: tipPreviewHeight)
        .background(backgroundColor, in: shape)
        .clipShape(shape)
        .modifier(ReaderTipPreviewHighlight(changes: [
            Double(headerMode), Double(footerMode), headerVisible ? 1 : 0,
            showHeaderLine ? 1 : 0, showFooterLine ? 1 : 0,
            headerPaddingLeft, headerPaddingRight, headerPaddingTop, headerPaddingBottom,
            footerPaddingLeft, footerPaddingRight, footerPaddingTop, footerPaddingBottom
        ] + (header + footer).map(Double.init)))
        .accessibilityIdentifier("reader.tipPreview")
    }

    private var readerTipPreviewDivider: some View {
        Rectangle().fill(foregroundColor.opacity(0.35)).frame(height: 0.5)
    }

    private func readerTipPreviewRow(_ values: [Int], date: Date, isHeader: Bool, scale: CGFloat) -> some View {
        Group {
            if isHeader ? headerVisible : footerVisible {
                readerTipRow(values, date: date, showDivider: false, isHeader: isHeader, previewScale: scale)
            } else {
                Text(isHeader ? "页眉已隐藏" : "页脚已隐藏")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 16)
    }

    @ViewBuilder var otherStyleSections: some View {
        ReaderSettingsGroup(title: "翻页与滚动", footer: pageAnimation == 3
            ? "上下滑动连续阅读，点击两侧滚动一屏。" : "左右滑动或点击两侧翻页。") {
            ReaderSettingsChoice(title: "翻页方式", selection: $pageAnimation,
                                 options: [2, 0, 1, 3, 4].map { ($0, Self.pageAnimationChoices[$0].title) })
        }
        ReaderSettingsGroup(title: "翻页操作") {
            Button {
                isAutoReading = false
                showsClickActionSettings = true
            } label: {
                ReaderSettingsNavigationLabel(title: "点击区域设置")
                    .readerSettingsRow().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle("顶部返回章首", isOn: $scrollsToTop).readerSettingsRow()
        }
    }

    static let pageAnimationChoices: [(value: Int, title: String, icon: String)] = [
        (0, "覆盖", "rectangle.on.rectangle"),
        (1, "平滑", "rectangle.portrait.and.arrow.right"),
        (2, "仿真", "book.pages"),
        (3, "滚动", "arrow.up.and.down"),
        (4, "无动画", "rectangle")
    ]

    func valueSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1,
        marginID: String? = nil,
        format: @escaping (Double) -> String
    ) -> some View {
        ReadingPreviewSlider(title: title, id: marginID ?? title, value: value, range: range,
                             step: step, format: format, activeSlider: $activeSlider, capsule: true)
            .readerSettingsRow()
    }

    @ViewBuilder func marginGuides(group: String, top: Double, bottom: Double, left: Double, right: Double) -> some View {
        if let activeSlider, activeSlider.id.hasPrefix(group) {
            GeometryReader { geometry in
                ZStack {
                    marginBand(isActive: activeSlider.id == "\(group)上边距")
                        .frame(width: geometry.size.width, height: min(CGFloat(top), geometry.size.height))
                        .frame(maxHeight: .infinity, alignment: .top)
                    marginBand(isActive: activeSlider.id == "\(group)下边距")
                        .frame(width: geometry.size.width, height: min(CGFloat(bottom), geometry.size.height))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    marginBand(isActive: activeSlider.id == "\(group)左边距")
                        .frame(width: min(CGFloat(left), geometry.size.width), height: geometry.size.height)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    marginBand(isActive: activeSlider.id == "\(group)右边距")
                        .frame(width: min(CGFloat(right), geometry.size.width), height: geometry.size.height)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .overlay(alignment: .top) {
                    if group == "正文" {
                        Text("\(activeSlider.id) \(Int(activeSlider.displayValue)) pt")
                            .font(.caption.weight(.semibold))
                            .padding(6)
                            .background(.regularMaterial, in: Capsule())
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    func marginBand(isActive: Bool) -> some View {
        // One muted hue for every edge; only the current edge is emphasized.
        let tint = Color(red: 0.43, green: 0.51, blue: 0.57)
        return tint.opacity(isActive ? 0.22 : 0.09)
            .overlay {
                Rectangle().strokeBorder(tint.opacity(isActive ? 0.6 : 0.24), lineWidth: 1)
            }
    }

    static let readerTipChoices: [(Int, String)] = [
        (0, "不显示"), (7, "书名"), (1, "章节名"), (2, "时间"), (3, "电量图标"),
        (10, "电量百分比"), (4, "页码"), (5, "全书进度 %"), (11, "章节序号（如 12/345）"),
        (6, "页码与进度"), (8, "时间与电量"), (9, "时间与电量百分比")
    ]

    func tipPicker(_ title: String, selection: Binding<Int>) -> some View {
        ReaderSettingsChoice(title: title, selection: selection, options: Self.readerTipChoices)
    }

    var clickActions: [Int] {
        // Keep persisted action IDs stable; the removed sync action becomes a no-op.
        [clickActionTL, clickActionTC, clickActionTR, clickActionML, 0, clickActionMR, clickActionBL, clickActionBC, clickActionBR]
            .map { $0 == 12 ? -1 : $0 }
    }

    static let tapActionChoices: [(Int, String)] = [
        (-1, "无动作"), (0, "菜单"), (1, "下一页"), (2, "上一页"),
        (3, "下一章"), (4, "上一章"), (5, "朗读上一段"), (6, "朗读下一段"),
        (7, "添加书签"), (8, "编辑正文"), (9, "替换(启用/禁用)"), (10, "目录"),
        (11, "搜索正文"), (13, "暂停/继续朗读")
    ]

    var clickActionSettings: some View {
        ReaderTapZoneEditor(x1: $tapX1, x2: $tapX2, y1: $tapY1, y2: $tapY2,
                            actions: clickActions, choices: Self.tapActionChoices, background: readerChromeBackground,
                            foreground: readerChromeTint, actionBinding: clickActionBinding)
    }

    var clickActionPanel: some View {
        ReaderChromePanel(background: readerChromeBackground) {
            VStack(alignment: .leading, spacing: 0) {
                ReaderSettingsHeader(title: "点击区域设置", back: {
                    showsClickActionSettings = false
                }, reset: {
                    tapX1 = 1.0 / 3; tapX2 = 2.0 / 3; tapY1 = 1.0 / 3; tapY2 = 2.0 / 3
                    clickActionTL = 2; clickActionTC = 2; clickActionTR = 1
                    clickActionML = 2; clickActionMR = 1
                    clickActionBL = 2; clickActionBC = 1; clickActionBR = 1
                })
                Text("拖动分界线调整大小，点击区块设置动作。")
                    .font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 16)
        }
    }

    func clickActionBinding(at index: Int) -> Binding<Int> {
        let binding: Binding<Int> = switch index {
        case 0: $clickActionTL
        case 1: $clickActionTC
        case 2: $clickActionTR
        case 3: $clickActionML
        case 5: $clickActionMR
        case 6: $clickActionBL
        case 7: $clickActionBC
        default: $clickActionBR
        }
        return Binding(
            get: { binding.wrappedValue == 12 ? -1 : binding.wrappedValue },
            set: { binding.wrappedValue = $0 }
        )
    }

    func handleTapAction(_ action: Int) {
        if isStylePreview {
            showsStyleControls = true
            return
        }
        switch action {
        case 0:
            // 自动阅读中点中间只呼出/收起自动阅读控制条，不打断阅读。
            if isAutoReading || showsAutoReadControls { showsAutoReadControls.toggle() }
            else { showsReaderMenu.toggle() }
        case 3: if model.canGoNext { moveChapter(1) }
        case 4: if model.canGoPrevious { moveChapter(-1) }
        case 5: speech.previousSegment()
        case 6: speech.nextSegment()
        case 7: addBookmark()
        case 8:
            guard model.canEditContent else { return }
            showsReaderMenu = false
            editedContent = model.rawContent
            contentEditError = nil
            showsContentEditor = true
        case 9:
            showsReaderMenu = false
            let updatedBook = model.toggleReplaceRules(position: readerPosition)
            Task {
                await library.addOrUpdate(updatedBook)
            }
        case 10:
            openTableOfContents()
        case 11:
            showsContentSearch = true
        case 13:
            isAutoReading = false
            guard speech.isSpeaking || speech.isPaused else { toggleSpeech(); return }
            configureSpeech()
            if let engine = selectedHTTPEngine {
                speech.pauseOrResumeHTTP(engine: engine, text: model.content, continuesAcrossChapters: true)
            } else {
                speech.pauseOrResume(text: model.content, continuesAcrossChapters: true)
            }
        default: break
        }
    }

    var screenStyleSection: some View {
        ReaderSettingsGroup(title: "屏幕") {
            ReaderSettingsChoice(title: "屏幕方向", selection: $screenOrientation, options: [
                ("0", "跟随系统"), ("1", "竖向"), ("2", "横向"), ("3", "跟随传感器"), ("4", "反向竖屏"), ("5", "反向横屏")
            ])
            Toggle("阅读时保持亮屏", isOn: $keepScreenOn).readerSettingsRow()
            if #available(iOS 16.0, *) {
                Toggle("阅读时隐藏小横条", isOn: $hideHomeIndicator).readerSettingsRow()
            }
            Toggle("隐藏状态栏", isOn: $hideStatusBar).readerSettingsRow()
        }
    }
}

private struct ReaderTipPreviewHighlight: ViewModifier {
    let changes: [Double]
    @State private var highlight = false
    @State private var revision = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(highlight ? Color.accentColor : .primary.opacity(0.12), lineWidth: highlight ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
            .onChange(of: changes) { _ in
                highlight = true
                revision &+= 1
            }
            .task(id: revision) {
                guard highlight else { return }
                try? await Task.sleep(nanoseconds: 150_000_000)
                if !Task.isCancelled { highlight = false }
            }
    }
}
