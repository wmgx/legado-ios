import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 自动阅读控制、阅读设置面板与点击区域
extension ReaderView {
    var autoReadControls: some View {
        VStack(spacing: 12) {
            Text("自动阅读").font(.headline)
                .frame(maxWidth: .infinity)
            HStack {
                Button(isAutoReading ? "暂停" : "开始", systemImage: isAutoReading ? "pause.fill" : "play.fill") {
                    if isAutoReading { isAutoReading = false } else { startAutoReading() }
                }
                .frame(minWidth: 64, minHeight: 44)
                .accessibilityIdentifier("reader.autoToggle")
                Button("停止", systemImage: "stop.fill", role: .destructive) {
                    isAutoReading = false
                    showsAutoReadControls = false
                }
                .frame(minWidth: 64, minHeight: 44)
                .accessibilityIdentifier("reader.autoStop")
            }
            HStack {
                Text("每屏").font(.subheadline)
                Slider(value: Binding(get: { Double(autoReadSpeed) }, set: { autoReadSpeed = Int($0.rounded()) }), in: 1...120, step: 1)
                    .accessibilityLabel("自动翻页速度")
                Text("\(autoReadSpeed) 秒").monospacedDigit().frame(minWidth: 56)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: 640)
        .background(ReadingTheme.canvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(ReadingTheme.separator, lineWidth: 1) }
        .foregroundStyle(.primary).tint(.primary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.autoControls")
    }


    var styleControls: some View {
        VStack(spacing: 0) {
            let reset = Button("重置本分类") { restoreCurrentStyleDefaults() }
                .accessibilityHint("恢复当前分类的默认设置")
            let done = Button("完成") {
                if isStylePreview { dismiss() }
                else { showsStyleControls = false }
            }
            // Reserve the wider button's width on both sides of the title.
            let buttonSpace = ZStack { reset; done }.hidden().accessibilityHidden(true)
            HStack(spacing: 0) {
                buttonSpace.overlay(alignment: .leading) { reset }
                Text("阅读设置").font(.headline)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                buttonSpace.overlay(alignment: .trailing) { done }
            }
            .font(.subheadline).frame(minHeight: 44).padding(.horizontal, 8).padding(.top, 4)
            Divider()
            VStack(spacing: 0) {
                Picker("样式分类", selection: $styleSection) {
                    Text("文字").tag(0)
                    Text("布局").tag(1)
                    Text("外观").tag(2)
                    Text("翻页").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityIdentifier("reader.style.categories")
                .onChange(of: styleSection) { _ in activeSlider = nil }

                Form {
                    switch styleSection {
                    case 0: typographyStyleSections
                    case 1: marginStyleSections
                    case 2:
                        backgroundStyleSection
                        screenStyleSection
                    default: otherStyleSections
                    }
                }
                .pickerStyle(.menu)
                .readingScrollContentBackgroundHidden()
                .accessibilityIdentifier("reader.settingsForm")
                .id(styleSection)
            }
        }
        .foregroundStyle(.primary).tint(.primary)
        .readingPhotoPicker(isPresented: $showsBackgroundPicker) { data in
            backgroundError = nil
            do {
                backgroundImage = try ReaderBackgroundStore.save(data)
                useBackgroundImage = true
            } catch {
                backgroundError = error.localizedDescription
            }
        } onError: { error in
            backgroundError = error.localizedDescription
        }
        .fileImporter(
            isPresented: $showsFontImporter,
            allowedContentTypes: [.font, .data],
            allowsMultipleSelection: false
        ) { result in
            fontError = nil
            do {
                guard let source = try result.get().first else { return }
                fontPath = try ReaderFontStore.install(from: source)
            } catch {
                fontError = error.localizedDescription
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
            theme = "wechat"
            useBackgroundImage = false
            backgroundError = nil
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
        Section("字号与间距") {
            valueSlider("字号", value: $fontSize, range: 5...50, format: { "\(Int($0))" })
            valueSlider("行间距", value: $lineSpacing, range: 0...50, format: { "\(Int($0))" })
        }
        Section {
            DisclosureGroup("字体与段落") {
                valueSlider("字间距", value: $letterSpacing, range: -0.5...0.5, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" })
                valueSlider("段距", value: $paragraphSpacing, range: 0...50, format: { "\(Int($0)) pt" })
                Text("字间距按字号的百分比调整；行距、段距和边距使用 pt。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("字重", selection: $fontWeight) {
                    Text("正常").tag(0)
                    Text("粗体").tag(1)
                    Text("细体").tag(2)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Picker("段首缩进", selection: Binding(
                        get: { editsParagraphIndent || !["", "　　"].contains(paragraphIndent) ? 2 : paragraphIndent.isEmpty ? 0 : 1 },
                        set: { value in
                            editsParagraphIndent = value == 2
                            if value == 0 { paragraphIndent = "" }
                            else if value == 1 { paragraphIndent = "　　" }
                        }
                    )) {
                        Text("不缩进").tag(0)
                        Text("两字").tag(1)
                        Text("自定义").tag(2)
                    }
                    if editsParagraphIndent || !["", "　　"].contains(paragraphIndent) {
                        TextField("请输入缩进字符", text: $paragraphIndent)
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel("段落缩进字符")
                    }
                    Text("控制每段开头的缩进，默认两个全角空格；清空后不缩进。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button(fontPath.isEmpty ? "选择字体文件" : "更换字体文件", systemImage: "textformat") {
                    showsFontImporter = true
                }
                HStack {
                    Text("当前字体")
                    Spacer()
                    Text(fontPath.isEmpty ? "系统默认" : URL(fileURLWithPath: fontPath).lastPathComponent)
                        .foregroundStyle(.secondary)
                }
                if !fontPath.isEmpty {
                    Button("恢复默认字体", role: .destructive) { fontPath = "" }
                }
                if let fontError {
                    Text(fontError).font(.footnote).foregroundStyle(.red)
                }
                Picker("下划线", selection: $underlineMode) {
                    Text("关闭").tag(0)
                    Text("实线").tag(1)
                    Text("虚线").tag(2)
                }
                Toggle("两端对齐", isOn: $fullJustify)
            }
            DisclosureGroup("章节标题") {
                Picker("标题模式", selection: $titleMode) {
                    Text("左对齐").tag(0)
                    Text("居中").tag(1)
                    Text("隐藏").tag(2)
                }
                .pickerStyle(.segmented)
                valueSlider("标题字号增量", value: $titleSize, range: -10...30, format: { String(format: "%+.0f", $0) })
                valueSlider("标题上间距", value: $titleTopSpacing, range: 0...100, format: { "\(Int($0))" })
                valueSlider("标题下间距", value: $titleBottomSpacing, range: 0...100, format: { "\(Int($0))" })
            }
        }
    }

    @ViewBuilder var marginStyleSections: some View {
        Section("正文边距") {
            // 同步平移左右边距，保留两边原有差值，不悄悄把右边距改成和左边一样。
            valueSlider("左右边距", value: Binding(get: { paddingLeft }, set: { value in
                paddingRight = min(max(paddingRight + value - paddingLeft, 0), 100)
                paddingLeft = value
            }), range: 0...100, marginID: "正文左边距", format: { "\(Int($0)) pt" })
            DisclosureGroup("分别调整四边") {
                valueSlider("左边距", value: $paddingLeft, range: 0...100, marginID: "正文左边距", format: { "\(Int($0)) pt" })
                valueSlider("右边距", value: $paddingRight, range: 0...100, marginID: "正文右边距", format: { "\(Int($0)) pt" })
                valueSlider("上边距", value: $paddingTop, range: 0...100, marginID: "正文上边距", format: { "\(Int($0)) pt" })
                valueSlider("下边距", value: $paddingBottom, range: 0...100, marginID: "正文下边距", format: { "\(Int($0)) pt" })
            }
        }
        Section("页眉页脚") {
            readerTipPreview
                .listRowInsets(.init(top: 12, leading: 16, bottom: 12, trailing: 16))
            DisclosureGroup("页眉") {
                Picker("页眉显示", selection: $headerMode) {
                    Text("状态栏显示时隐藏").tag(0)
                    Text("显示").tag(1)
                    Text("隐藏").tag(2)
                }
                if headerMode != 2 {
                    tipPicker("页眉左", selection: $tipHeaderLeft)
                    tipPicker("页眉中", selection: $tipHeaderMiddle)
                    tipPicker("页眉右", selection: $tipHeaderRight)
                    Toggle("页眉分隔线", isOn: $showHeaderLine)
                    valueSlider("左边距", value: $headerPaddingLeft, range: 0...100, marginID: "页眉左边距", format: { "\(Int($0))" })
                    valueSlider("右边距", value: $headerPaddingRight, range: 0...100, marginID: "页眉右边距", format: { "\(Int($0))" })
                    valueSlider("上边距", value: $headerPaddingTop, range: 0...100, marginID: "页眉上边距", format: { "\(Int($0))" })
                    valueSlider("下边距", value: $headerPaddingBottom, range: 0...100, marginID: "页眉下边距", format: { "\(Int($0))" })
                }
            }
            DisclosureGroup("页脚") {
                Picker("页脚显示", selection: $footerMode) {
                    Text("显示").tag(0)
                    Text("隐藏").tag(1)
                }
                if footerMode != 1 {
                    tipPicker("页脚左", selection: $tipFooterLeft)
                    tipPicker("页脚中", selection: $tipFooterMiddle)
                    tipPicker("页脚右", selection: $tipFooterRight)
                    Toggle("页脚分隔线", isOn: $showFooterLine)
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
                let scale = geometry.size.width / max(UIScreen.main.bounds.width, 1)
                let bodyWidth = max(geometry.size.width - (paddingLeft + paddingRight) * scale, 0)
                let lineCount = 5
                let lineHeight: CGFloat = 6
                let lineSpacing: CGFloat = 14
                let bodyHeight = CGFloat(lineCount) * lineHeight + CGFloat(lineCount - 1) * lineSpacing
                let headerHeight = ceil(UIFont.systemFont(ofSize: headerVisible ? 12 : 11).lineHeight)
                let footerHeight = ceil(UIFont.systemFont(ofSize: footerVisible ? 12 : 11).lineHeight)
                let verticalSpace = max(0, geometry.size.height - bodyHeight - headerHeight - footerHeight)
                let verticalPadding = (headerVisible ? headerPaddingTop + headerPaddingBottom : 0)
                    + (footerVisible ? footerPaddingTop + footerPaddingBottom : 0)
                let verticalScale = verticalPadding > 0 ? min(scale, verticalSpace / verticalPadding) : scale
                VStack(spacing: 0) {
                    readerTipPreviewRow(header, date: context.date, isHeader: true, scale: scale, verticalScale: verticalScale)
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: lineSpacing) {
                        ForEach(0..<lineCount) { line in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(foregroundColor.opacity(0.12))
                                .frame(width: bodyWidth * (line == lineCount - 1 ? 0.6 : 1), height: lineHeight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, paddingLeft * scale)
                    Spacer(minLength: 0)
                    readerTipPreviewRow(footer, date: context.date, isHeader: false, scale: scale, verticalScale: verticalScale)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("页眉页脚预览")
            .accessibilityValue([
                headerVisible ? header.map { readerTipText($0, date: context.date) }.filter { !$0.isEmpty }.joined(separator: "，") : "页眉已隐藏",
                footerVisible ? footer.map { readerTipText($0, date: context.date) }.filter { !$0.isEmpty }.joined(separator: "，") : "页脚已隐藏"
            ].filter { !$0.isEmpty }.joined(separator: "；"))
        }
        .frame(height: 168)
        .background(backgroundColor, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(foregroundColor.opacity(0.12), lineWidth: 0.5) }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    @ViewBuilder
    func readerTipPreviewRow(
        _ values: [Int], date: Date, isHeader: Bool, scale: CGFloat, verticalScale: CGFloat
    ) -> some View {
        if isHeader ? headerVisible : footerVisible {
            readerTipRow(values, date: date, showDivider: isHeader ? showHeaderLine : showFooterLine,
                         isHeader: isHeader, previewScale: scale)
                .padding(.top, (isHeader ? headerPaddingTop : footerPaddingTop) * verticalScale)
                .padding(.bottom, (isHeader ? headerPaddingBottom : footerPaddingBottom) * verticalScale)
        } else {
            Text(isHeader ? "页眉已隐藏" : "页脚已隐藏")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }

    var backgroundStyleSection: some View {
        Section("阅读背景") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(ReaderStylePreset.legadoDefaults) { preset in
                        let isSelected = resolvedStyle.id == preset.id
                        Button {
                            useBackgroundImage = false
                            if preset.id == "night" {
                                if !isAppDark { themeMode = "2" }
                            } else {
                                theme = preset.id
                                if isAppDark { themeMode = "1" }
                            }
                        } label: {
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(uiColor: preset.background))
                                    .frame(width: 54, height: 72)
                                    .overlay {
                                    Text("文字")
                                        .font(.caption)
                                        .foregroundStyle(Color(uiColor: preset.foreground))
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            Color(uiColor: preset.foreground).opacity(isSelected ? 0.4 : 0.12),
                                            lineWidth: isSelected ? 1.25 : 0.75
                                        )
                                }
                                .overlay(alignment: .topTrailing) {
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color(uiColor: preset.foreground))
                                            .padding(6)
                                    }
                                }
                                Text(preset.name)
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(themeMode == "3" && preset.id == "night")
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            Button("选择背景图片", systemImage: "photo") {
                backgroundError = nil
                showsBackgroundPicker = true
            }
            if backgroundImage != nil {
                HStack(spacing: 0) {
                    Text("使用背景图片")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { useBackgroundImage.toggle() }
                        .accessibilityHidden(true)
                    Toggle("使用背景图片", isOn: $useBackgroundImage)
                        .labelsHidden()
                        .fixedSize()
                }
                Button("删除背景图片", systemImage: "trash", role: .destructive) {
                    ReaderBackgroundStore.remove()
                    backgroundImage = nil
                    useBackgroundImage = false
                }
            }
            if let backgroundError {
                Text(backgroundError).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder var otherStyleSections: some View {
        Section("翻页与滚动") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Self.pageAnimationChoices, id: \.0) { choice in
                        Button {
                            pageAnimation = choice.value
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: choice.icon)
                                    .font(.headline)
                                Text(choice.title)
                                    .font(.caption2)
                            }
                            .foregroundStyle(pageAnimation == choice.value ? ReadingTheme.onAccent : Color.primary)
                            .frame(width: 58, height: 54)
                            .background(
                                pageAnimation == choice.value ? ReadingTheme.accentFill : Color.secondary.opacity(0.1),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                                .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(pageAnimation == choice.value ? ReadingTheme.selectionBorder : .clear, lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(pageAnimation == choice.value ? .isSelected : [])
                    }
                }
            }
            Text(pageAnimation == 3
                ? "上下滑动连续阅读，点击两侧滚动一屏"
                : "左右滑动或点击两侧翻页")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("翻页操作") {
            Button("点击区域设置") {
                showsStyleControls = false
                isAutoReading = false
                showsClickActionSettings = true
            }
            Toggle("顶部返回章首", isOn: $scrollsToTop)
        }
    }

    static let pageAnimationChoices: [(value: Int, title: String, icon: String)] = [
        (0, "覆盖", "rectangle.on.rectangle"),
        (1, "滑动", "rectangle.portrait.and.arrow.right"),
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
                             step: step, format: format, activeSlider: $activeSlider)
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
        Picker(title, selection: selection) {
            ForEach(Self.readerTipChoices, id: \.0) { value, name in
                Text(name).tag(value)
            }
        }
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
                            actions: clickActions, choices: Self.tapActionChoices,
                            actionBinding: clickActionBinding) { showsClickActionSettings = false }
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
            editedContent = model.content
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
            showsReaderMenu = false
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

    @ViewBuilder var screenStyleSection: some View {
                Section("屏幕") {
                    Picker("屏幕方向", selection: $screenOrientation) {
                        Text("跟随系统").tag("0")
                        Text("竖向").tag("1")
                        Text("横向").tag("2")
                        Text("跟随传感器").tag("3")
                        Text("反向竖屏").tag("4")
                        Text("反向横屏").tag("5")
                    }
                    Toggle("阅读时保持亮屏", isOn: $keepScreenOn)
                    if #available(iOS 16.0, *) {
                        Toggle("阅读时隐藏小横条", isOn: $hideHomeIndicator)
                    }
                    Toggle("隐藏状态栏", isOn: $hideStatusBar)
                }
        Section {
            Toggle("使用系统亮度", isOn: $followsSystemBrightness)
                .onChange(of: followsSystemBrightness) { enabled in
                    if enabled {
                    followsSystemBrightness = true
                    storedReaderBrightness = 0
                    UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
                    readerBrightness = brightnessBeforeReading
                    } else if storedReaderBrightness < 0.05 {
                        brightnessBeforeReading = Double(UIScreen.main.brightness)
                        readerBrightness = max(brightnessBeforeReading, 0.05)
                        storedReaderBrightness = readerBrightness
                    }
                }
            if !followsSystemBrightness {
                Slider(value: readerBrightnessBinding, in: 0.05...1) { Text("阅读亮度") }
                    .accessibilityLabel("阅读亮度")
                    .accessibilityIdentifier("reader.brightness")
            }
        } header: { Text("亮度") } footer: {
            Text("开启后由系统控制亮度。手动调节仅在阅读时生效，退出阅读后恢复原先亮度。")
        }
    }
}
