import UIKit

@MainActor
final class ReaderScrollCell: UICollectionViewCell {
    let canvas = ReaderScrollCanvas()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(canvas)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); canvas.frame = contentView.bounds }
    override func prepareForReuse() { super.prepareForReuse(); canvas.dismissSelection() }
}

@MainActor
final class ReaderScrollCanvas: UIView {
    private var left: ReaderSelectableTextView?
    private var right: ReaderSelectableTextView?
    var onAddPurification: ((String) -> Void)? {
        didSet { left?.onAddPurification = onAddPurification; right?.onAddPurification = onAddPurification }
    }
    private var speechConfiguration: ReaderTextView?
    private var drawsGlyphs = false
    private weak var loadedChapter: ReaderScrollChapterLayout?
    func configure(block: ReaderScrollBlock, configuration: ReaderTextView) {
        self.block = block
        configureSpeech(configuration)
    }
    func configureSpeech(_ configuration: ReaderTextView) {
        let colorChanged = speechConfiguration?.foregroundColor != configuration.foregroundColor
        speechConfiguration = configuration
        let direct = configuration.isAutoReading && !configuration.isAutoReadPaused
            && !UIAccessibility.isVoiceOverRunning && !hasSelection
        if drawsGlyphs != direct {
            drawsGlyphs = direct
            setNeedsLayout()
            setNeedsDisplay()
        }
        if direct {
            block?.chapter.setGlyphColor(configuration.foregroundColor)
            if colorChanged { setNeedsDisplay() }
        } else {
            prepareTextViews()
            updateSpeechControls()
        }
    }
    private func updateSpeechControls() {
        guard let block, let config = speechConfiguration else { return }
        let chapter = block.chapter
        let highlight = chapter.chapter.id == config.chapterIndex ? config.speechRange : nil
        for view in [left, block.secondGlyphRange == nil ? nil : right].compactMap({ $0 }) {
            view.updateDrawingColor(config.foregroundColor)
            view.speechIsPaused = config.speechIsPaused
            view.speechBackgroundIsDark = (config.pageBackgroundColor ?? config.backgroundColor).readerLuminance < 0.5
            view.updateSpeechPresentation(bodyRange: NSRange(location: chapter.bodyStart, length: chapter.chapter.content.utf16.count),
                highlight: highlight.map { NSRange(location: $0.location + chapter.bodyStart, length: $0.length) },
                buttonPrefix: "reader.paragraph.\(chapter.chapter.id)",
                onPlay: chapter.chapter.error == nil ? config.onSpeakParagraph.map { action in { action(chapter.chapter.id, $0) } } : nil)
            // Text storage edits can re-enable this gesture; the collection owns scrolling.
            view.panGestureRecognizer.isEnabled = false
        }
    }
    var hasSelection: Bool { left?.hasActiveSelection == true || right?.hasActiveSelection == true }
    func dismissSelection() {
        left?.dismissSelection()
        right?.dismissSelection()
    }
    var block: ReaderScrollBlock? {
        didSet { setNeedsLayout(); setNeedsDisplay() }
    }

    private func prepareTextViews() {
        guard let block, loadedChapter !== block.chapter else { return }
        loadedChapter = block.chapter
        if left == nil { left = makeTextView() }
        left?.attributedText = block.chapter.storage
        if block.chapter.hasFacingPage {
            if right == nil { right = makeTextView() }
            right?.attributedText = block.chapter.storage
        }
        if let color = speechConfiguration?.foregroundColor {
            left?.updateDrawingColor(color, force: true)
            if block.chapter.hasFacingPage { right?.updateDrawingColor(color, force: true) }
        }
    }

    // Scrolling can draw the chapter's already laid-out glyphs. A touch still
    // goes to the selectable text view and uses its normal selection menu.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if drawsGlyphs, event?.type == .touches, bounds.contains(point) {
            drawsGlyphs = false
            prepareTextViews()
            setNeedsDisplay()
            setNeedsLayout()
            layoutIfNeeded()
        }
        return super.hitTest(point, with: event)
    }

    override func draw(_ rect: CGRect) {
        guard drawsGlyphs, let block else { return }
        let chapter = block.chapter
        let first = NSRange(location: block.glyphRange.location,
                            length: (block.secondGlyphRange?.location ?? NSMaxRange(block.glyphRange)) - block.glyphRange.location)
        chapter.manager.drawGlyphs(forGlyphRange: first, at: CGPoint(x: chapter.left, y: -block.top))
        if let second = block.secondGlyphRange {
            chapter.manager.drawGlyphs(forGlyphRange: second, at: CGPoint(x: chapter.columnWidth + 24 + chapter.left, y: -block.secondTop))
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
    }

    private func makeTextView() -> ReaderSelectableTextView {
        let textView = ReaderSelectableTextView(frame: .zero, textContainer: nil)
        textView.onAddPurification = onAddPurification
        textView.scrollsToTop = false
        textView.isEditable = false
        textView.isSelectable = true
        // TextKit must lay out offscreen glyphs for each block's content offset.
        textView.isScrollEnabled = true
        textView.panGestureRecognizer.isEnabled = false
        textView.showsVerticalScrollIndicator = false
        textView.backgroundColor = .clear
        textView.isOpaque = false
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainer.widthTracksTextView = false
        textView.delegate = textView
        textView.accessibilityIdentifier = "reader.text"
        addSubview(textView)
        return textView
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let block else { return }
        left?.isHidden = drawsGlyphs
        right?.isHidden = drawsGlyphs || block.secondGlyphRange == nil
        guard !drawsGlyphs else { return }
        prepareTextViews()
        guard let left else { return }
        let chapter = block.chapter
        left.frame = CGRect(x: chapter.left, y: 0, width: chapter.container.size.width, height: bounds.height)
        left.textContainer.size = chapter.container.size
        left.layoutManager.ensureLayout(for: left.textContainer)
        left.setContentOffset(CGPoint(x: 0, y: block.top), animated: false)
        if let right, !right.isHidden {
            right.frame = CGRect(x: chapter.columnWidth + 24 + chapter.left, y: 0, width: chapter.container.size.width, height: bounds.height)
            right.textContainer.size = chapter.container.size
            right.layoutManager.ensureLayout(for: right.textContainer)
            right.setContentOffset(CGPoint(x: 0, y: block.secondTop), animated: false)
        }
        updateSpeechControls()
    }
}
