import SwiftUI
import UIKit

private final class ReaderHighlightLayoutManager: NSLayoutManager {
    private(set) var speechRange: NSRange?
    private var speechColor: UIColor = .clear

    func setSpeechHighlight(_ range: NSRange?, color: UIColor) {
        guard range != speechRange || (range != nil && color != speechColor) else { return }
        let previous = speechRange
        speechRange = range
        speechColor = color
        let textRange = NSRange(location: 0, length: textStorage?.length ?? 0)
        for highlight in [previous, range].compactMap({ $0 }) {
            let visible = NSIntersectionRange(highlight, textRange)
            if visible.length > 0 { invalidateDisplay(forCharacterRange: visible) }
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        // Draw speech decoration without invalidating TextKit layout or its scroll offset.
        if glyphsToShow.length > 0, let speechRange, let textStorage, NSMaxRange(speechRange) <= textStorage.length,
           let container = textContainer(forGlyphAt: glyphsToShow.location, effectiveRange: nil) {
            let highlighted = NSIntersectionRange(glyphsToShow, glyphRange(forCharacterRange: speechRange, actualCharacterRange: nil))
            if highlighted.length > 0 {
                speechColor.setFill()
                enumerateEnclosingRects(forGlyphRange: highlighted,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    UIRectFillUsingBlendMode(rect.offsetBy(dx: origin.x, dy: origin.y), .normal)
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

// 可选择正文视图：选区菜单、净化规则、朗读高亮与段落播放按钮
class ReaderSelectableTextView: UITextView, UITextViewDelegate {
    override init(frame: CGRect, textContainer: NSTextContainer?) {
        if let textContainer { super.init(frame: frame, textContainer: textContainer) }
        else {
            let storage = NSTextStorage()
            let manager = ReaderHighlightLayoutManager()
            let container = ReaderLineContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            super.init(frame: frame, textContainer: container)
        }
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    fileprivate var drawingColor: UIColor?
    private var drawingStorageLength = -1

    func updateDrawingColor(_ color: UIColor, force: Bool = false) {
        let length = textStorage.length
        guard force || drawingColor != color || drawingStorageLength != length else { return }
        let animate = drawingColor != nil && drawingColor != color && window != nil
        drawingColor = color
        drawingStorageLength = length
        let applyColor = {
            let range = NSRange(location: 0, length: length)
            if length > 0 {
                self.textStorage.addAttributes([.foregroundColor: color, .underlineColor: color], range: range)
            }
            self.setNeedsDisplay()
        }
        if animate {
            UIView.transition(with: self, duration: 0.25, options: [.transitionCrossDissolve, .curveEaseInOut, .allowUserInteraction],
                              animations: applyColor)
        } else { applyColor() }
    }

    var onAddPurification: ((String) -> Void)?
    var speechIsPaused = false
    var isSelectionMenuVisible = false
    var hasActiveSelection: Bool { selectedRange.length > 0 || isSelectionMenuVisible }

    func dismissSelection() {
        guard hasActiveSelection else { return }
        isSelectionMenuVisible = false
        selectedRange = NSRange(location: 0, length: 0)
        resignFirstResponder()
    }

    private var speechBodyRange = NSRange(location: 0, length: 0)
    private var paragraphPlayback: ((Int) -> Void)?
    private var paragraphButtonPrefix = "reader.paragraph"
    private var paragraphButtons: [Int: UIButton] = [:]

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if bounds.contains(point), isUserInteractionEnabled, !isHidden, alpha > 0.01,
           let button = paragraphButtons.values.first(where: {
               !$0.isHidden && $0.isUserInteractionEnabled && $0.frame.contains(point)
           }) {
            return button.hitTest(convert(point, to: button), with: event)
        }
        return super.hitTest(point, with: event)
    }

    var speechBackgroundIsDark = false

    func updateSpeechPresentation(bodyRange: NSRange, highlight: NSRange?, buttonPrefix: String,
                                  onPlay: ((Int) -> Void)?) {
        let body = NSIntersectionRange(bodyRange, NSRange(location: 0, length: textStorage.length))
        let next = highlight.flatMap { value -> NSRange? in
            let range = NSIntersectionRange(value, body)
            return range.length > 0 ? range : nil
        }
        (layoutManager as? ReaderHighlightLayoutManager)?.setSpeechHighlight(
            next, color: UIColor.readerSpeechOrange.withAlphaComponent(speechBackgroundIsDark ? 0.30 : 0.22)
        )
        speechBodyRange = body
        paragraphPlayback = onPlay
        paragraphButtonPrefix = buttonPrefix
        updateParagraphButtons()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateParagraphButtons()
    }

    private func updateParagraphButtons() {
        guard paragraphPlayback != nil, speechBodyRange.length > 0, bounds.width > 0, bounds.height > 0 else {
            paragraphButtons.values.forEach { $0.removeFromSuperview() }; paragraphButtons.removeAll()
            return
        }
        let visible = bounds.offsetBy(dx: -textContainerInset.left, dy: -textContainerInset.top)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        let characters = NSIntersectionRange(layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), speechBodyRange)
        let source = textStorage.string as NSString
        var location = characters.location
        var shown = Set<Int>()
        while location < NSMaxRange(characters) {
            let paragraph = NSIntersectionRange(source.paragraphRange(for: NSRange(location: location, length: 0)), speechBodyRange)
            guard paragraph.length > 0 else { break }
            let first = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: paragraph)
            if first.location != NSNotFound {
                let glyph = layoutManager.glyphRange(forCharacterRange: first, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyph, in: textContainer)
                var lineGlyphs = NSRange()
                layoutManager.lineFragmentUsedRect(forGlyphAt: glyph.location, effectiveRange: &lineGlyphs)
                let line = layoutManager.boundingRect(forGlyphRange: lineGlyphs, in: textContainer)
                let lineSpacing = (textStorage.attribute(.paragraphStyle, at: first.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
                let y = textContainerInset.top + line.minY
                // 按钮只放在段首左侧的空白里（缩进 + 左边距），空间不够就不显示，绝不压住正文。
                let gutter = textContainerInset.left + rect.minX
                if gutter >= 20, y >= bounds.minY - 1, y < bounds.maxY {
                    let offset = paragraph.location - speechBodyRange.location
                    shown.insert(offset)
                    let button = paragraphButtons[offset] ?? UIButton(type: .system)
                    if paragraphButtons[offset] == nil {
                        button.addTarget(self, action: #selector(playParagraph(_:)), for: .touchUpInside)
                        paragraphButtons[offset] = button; addSubview(button)
                    }
                    button.tag = offset
                    let active = (layoutManager as? ReaderHighlightLayoutManager)?.speechRange.map { NSIntersectionRange($0, paragraph).length > 0 } == true
                    let color = (textStorage.attribute(.foregroundColor, at: first.location, effectiveRange: nil) as? UIColor) ?? .label
                    var configuration = UIButton.Configuration.plain()
                    configuration.image = UIImage(systemName: active && !speechIsPaused ? "pause.fill" : "play.fill")
                    configuration.preferredSymbolConfigurationForImage = .init(pointSize: 8, weight: .semibold)
                    configuration.baseForegroundColor = active ? .readerSpeechOrange.withAlphaComponent(0.9) : color.withAlphaComponent(0.45)
                    configuration.contentInsets = .zero
                    configuration.background.strokeColor = active ? .readerSpeechOrange.withAlphaComponent(0.9) : color.withAlphaComponent(0.3)
                    configuration.background.strokeWidth = 0.75
                    configuration.background.cornerRadius = 9
                    let width = min(44, gutter)
                    let side = max((width - 18) / 2, 1)
                    configuration.background.backgroundInsets = .init(top: 13, leading: side, bottom: 13, trailing: side)
                    button.configuration = configuration
                    button.frame = CGRect(x: gutter - width, y: y + (line.height - lineSpacing - 44) / 2, width: width, height: 44)
                    button.accessibilityIdentifier = "\(paragraphButtonPrefix).\(offset)"
                    button.accessibilityLabel = active ? (speechIsPaused ? "继续朗读此段" : "暂停朗读此段") : "从此段开始朗读"
                    button.accessibilityValue = String(source.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
                    bringSubviewToFront(button)
                }
            }
            location = NSMaxRange(paragraph)
        }
        for offset in Array(paragraphButtons.keys) where !shown.contains(offset) {
            paragraphButtons.removeValue(forKey: offset)?.removeFromSuperview()
        }
    }

    @objc private func playParagraph(_ sender: UIButton) { paragraphPlayback?(sender.tag) }

    @objc private func addPurificationRule() {
        guard selectedRange.length > 0, NSMaxRange(selectedRange) <= textStorage.length else { return }
        let selected = (textStorage.string as NSString).substring(with: selectedRange)
        selectedRange = NSRange(location: 0, length: 0)
        resignFirstResponder()
        onAddPurification?(selected)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(addPurificationRule) { return selectedRange.length > 0 && onAddPurification != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    override func becomeFirstResponder() -> Bool {
        if #unavailable(iOS 16.0) {
            UIMenuController.shared.menuItems = [UIMenuItem(title: "添加净化规则", action: #selector(addPurificationRule))]
        }
        return super.becomeFirstResponder()
    }

    @available(iOS 16.0, *)
    func selectionMenu(for range: NSRange) -> UIMenu {
        UIMenu(children: [
            UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copy(nil) },
            UIAction(title: "添加净化规则", image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { [weak self] _ in self?.addPurificationRule() }
        ])
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, willPresentEditMenuWith animator: any UIEditMenuInteractionAnimating) {
        isSelectionMenuVisible = true
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, willDismissEditMenuWith animator: any UIEditMenuInteractionAnimating) {
        isSelectionMenuVisible = false
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        selectionMenu(for: range)
    }
}

final class ReaderLayoutTextView: ReaderSelectableTextView {
    init() {
        let storage = NSTextStorage()
        let manager = ReaderHighlightLayoutManager()
        let container = ReaderLineContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func updatePageDrawingColor(_ color: UIColor, force: Bool) {
        updateDrawingColor(color, force: force)
        facingPage?.updateDrawingColor(color, force: force)
    }

    var hasTextSelection: Bool { hasActiveSelection || facingPage?.hasActiveSelection == true }
    func dismissTextSelection() {
        dismissSelection()
        facingPage?.dismissSelection()
    }
    var paginates = false
    var usesTwoPages = false {
        didSet { if usesTwoPages != oldValue { invalidatePagination() } }
    }
    var spreadStartCharacter = 0 {
        didSet { if spreadStartCharacter != oldValue { invalidatePagination() } }
    }
    var continuationText: NSAttributedString? {
        didSet { invalidatePagination() }
    }
    var continuationBodyStart = 0
    var preparedPages: (geometry: ReaderPageGeometry, pages: [ReaderTextPage])?
    private var paginationScale: CGFloat?
    var pageGeometry: ReaderPageGeometry {
        .init(width: textContainer.size.width, padding: textContainer.lineFragmentPadding,
              height: max(bounds.height - textContainerInset.top - textContainerInset.bottom, 1),
              scale: paginationScale ?? max(traitCollection.displayScale, 1))
    }
    func layoutPreview() -> ReaderLayoutTextView {
        Self.layoutPreview(geometry: pageGeometry, insets: textContainerInset, selectable: isSelectable)
    }

    static func layoutPreview(geometry: ReaderPageGeometry, insets: UIEdgeInsets = .zero,
                              selectable: Bool = true) -> ReaderLayoutTextView {
        let preview = ReaderLayoutTextView()
        // Prepare individual leaves. The live view groups leaves into spreads.
        preview.frame = CGRect(x: 0, y: 0, width: geometry.width + insets.left + insets.right,
                               height: geometry.height + insets.top + insets.bottom)
        preview.paginationScale = geometry.scale
        preview.isEditable = false
        preview.isSelectable = selectable
        preview.contentInsetAdjustmentBehavior = .never
        preview.textContainerInset = insets
        preview.textContainer.lineFragmentPadding = geometry.padding
        preview.textContainer.size.width = geometry.width
        return preview
    }

    func paginationPreview(for text: NSMutableAttributedString, fullJustify: Bool = false) -> ReaderLayoutTextView {
        let preview = layoutPreview()
        if fullJustify { ReaderTypography.fitLineEndPunctuation(in: text, layout: preview) }
        preview.attributedText = text
        preview.paginates = true
        preview.updatePagination()
        return preview
    }

    var onLayout: ((UITextView) -> Void)?
    private(set) var pages: [ReaderTextPage] = []
    private var paginationDirty = true
    private var paginationSize = CGSize.zero
    private var paginationInsets = UIEdgeInsets.zero
    private var paginationWidth: CGFloat = 0
    private(set) var isUpdatingPagination = false
    private(set) var isUpdatingLayout = false
    private let pageMask = CAShapeLayer()
    private var reportedSize = CGSize.zero
    private var reportedContentSize = CGSize.zero
    private var facingPage: ReaderLayoutTextView?
    private var facingContinuation = false
    private var startsWithSinglePage = false
    private var bodyGrid: (insets: UIEdgeInsets, cell: CGFloat)?

    var firstSpreadOffset: CGFloat {
        pages.isEmpty ? 0 : pages[startsWithSinglePage ? min(1, pages.count - 1) : 0].offset
    }

    var continuationPosition: Int? {
        guard facingContinuation, let right = facingPage, let page = right.pages.first else { return nil }
        let range = right.layoutManager.characterRange(forGlyphRange: page.glyphRange, actualGlyphRange: nil)
        return max(NSMaxRange(range) - continuationBodyStart, 0)
    }

    var speechBodyStart = 0
    var speechBodyLength = 0
    var speechBodyHighlight: NSRange?
    var speechChapter = 0
    var speechFollowingChapter: Int?
    var onSpeakParagraph: ((Int, Int) -> Void)?

    func updateSpeechControls() {
        let range = NSRange(location: speechBodyStart, length: speechBodyLength)
        let chapter = speechChapter
        updateSpeechPresentation(bodyRange: range,
            highlight: speechBodyHighlight.map { NSRange(location: $0.location + speechBodyStart, length: $0.length) },
            buttonPrefix: "reader.paragraph.\(speechChapter)",
            onPlay: onSpeakParagraph.map { action in { action(chapter, $0) } })
        if paginates { panGestureRecognizer.isEnabled = false }
        if let right = facingPage, !right.isHidden {
            let chapter = facingContinuation ? speechFollowingChapter : speechChapter
            let prefix = facingContinuation ? continuationBodyStart : speechBodyStart
            let length = facingContinuation ? max(right.textStorage.length - prefix, 0) : speechBodyLength
            right.accessibilityElementsHidden = onSpeakParagraph == nil
            right.speechBodyStart = prefix
            right.speechBodyLength = length
            right.speechBodyHighlight = facingContinuation ? nil : speechBodyHighlight
            right.speechIsPaused = speechIsPaused
            right.speechBackgroundIsDark = speechBackgroundIsDark
            right.speechChapter = chapter ?? speechChapter
            right.onSpeakParagraph = chapter == nil ? nil : onSpeakParagraph
            right.updateSpeechControls()
        }
    }

    private var columnWidth: CGFloat { usesTwoPages ? max((bounds.width - 24) / 2, 1) : bounds.width }

    func setBodyGrid(insets: UIEdgeInsets, cell: CGFloat) {
        bodyGrid = (insets, cell)
        updateColumnWidth()
    }

    private func updateColumnWidth() {
        if let bodyGrid {
            var insets = bodyGrid.insets
            let available = columnWidth - insets.left - insets.right - 2 * textContainer.lineFragmentPadding
            let grid = ReaderTypography.gridAlignedWidth(available: available, cell: bodyGrid.cell)
            insets.left += grid.inset
            insets.right += grid.inset
            if textContainerInset != insets { textContainerInset = insets }
        }
        if textContainer.widthTracksTextView != !usesTwoPages {
            textContainer.widthTracksTextView = !usesTwoPages
        }
        if usesTwoPages {
            let width = max(columnWidth - textContainerInset.left - textContainerInset.right, 1)
            if textContainer.size.width != width { textContainer.size.width = width }
        }
    }

    override var contentSize: CGSize {
        get { super.contentSize }
        set {
            var size = newValue
            if paginates, !paginationDirty, paginationSize == bounds.size,
               paginationInsets == textContainerInset, paginationWidth == textContainer.size.width,
               let last = pages.last {
                // The last page is allowed to keep its unused bottom space.
                // Otherwise UITextView clamps it upward into the previous page.
                size.height = last.offset + bounds.height
            }
            super.contentSize = size
        }
    }

    func invalidatePagination() {
        paginationDirty = true
        setNeedsLayout()
    }

    @discardableResult
    func updatePagination() -> Bool {
        guard paginates else {
            layer.mask = nil
            facingPage?.removeFromSuperview()
            facingPage = nil
            facingContinuation = false
            pages = []
            paginationDirty = true
            return false
        }
        guard !isUpdatingPagination, bounds.width > 0, bounds.height > 0 else { return false }
        isUpdatingPagination = true
        defer { isUpdatingPagination = false }
        updateColumnWidth()
        let changed = paginationDirty || paginationSize != bounds.size || paginationInsets != textContainerInset
            || paginationWidth != textContainer.size.width
        if changed {
            pages = preparedPages.flatMap { $0.geometry == pageGeometry ? $0.pages : nil } ?? ReaderTextPagination.pages(in: self, scale: pageGeometry.scale)
            preparedPages = nil
            startsWithSinglePage = false
            if usesTwoPages {
                let leaves = pages
                let character = min(max(spreadStartCharacter, 0), max(textStorage.length - 1, 0))
                let glyph = textStorage.length > 0 ? layoutManager.glyphIndexForCharacter(at: character) : 0
                startsWithSinglePage = ReaderTextPagination.index(containing: glyph, pages: leaves) % 2 == 1
                pages = []
                var index = 0
                while index < leaves.count {
                    var page = leaves[index]
                    let pairsNext = !(index == 0 && startsWithSinglePage) && index + 1 < leaves.count
                    if pairsNext {
                        let second = leaves[index + 1]
                        page = ReaderTextPage(glyphRange: NSUnionRange(page.glyphRange, second.glyphRange),
                                              offset: page.offset, visibleHeight: page.visibleHeight,
                                              secondOffset: second.offset)
                    }
                    pages.append(page)
                    index += pairsNext ? 2 : 1
                }
                let right = facingPage ?? ReaderLayoutTextView()
                right.paginates = true
                right.scrollsToTop = false
                right.isEditable = false
                right.isSelectable = isSelectable
                right.isUserInteractionEnabled = isSelectable
                right.onAddPurification = onAddPurification
                right.delegate = right
                right.accessibilityElementsHidden = true
                right.contentInsetAdjustmentBehavior = .never
                right.textContainerInset = textContainerInset
                right.textContainer.lineFragmentPadding = textContainer.lineFragmentPadding
                right.backgroundColor = .clear
                right.isOpaque = false
                right.attributedText = attributedText
                if let drawingColor { right.updateDrawingColor(drawingColor, force: true) }
                right.invalidatePagination()
                facingContinuation = false
                if facingPage == nil { addSubview(right); facingPage = right }
            } else {
                facingPage?.removeFromSuperview()
                facingPage = nil
                facingContinuation = false
            }
            paginationDirty = false
            paginationSize = bounds.size
            paginationInsets = textContainerInset
            paginationWidth = textContainer.size.width
        }
        let size = CGSize(width: contentSize.width, height: (pages.last?.offset ?? 0) + bounds.height)
        if contentSize != size { contentSize = size }
        updatePageMask()
        return changed
    }

    func updatePageMask() {
        guard paginates, !pages.isEmpty else { layer.mask = nil; return }
        let page = pages[ReaderTextPagination.index(at: contentOffset.y, pages: pages)]
        let height = min(max(page.offset + page.visibleHeight - contentOffset.y, 0), bounds.height)
        let path = UIBezierPath(rect: CGRect(x: 0, y: textContainerInset.top, width: columnWidth, height: height))
        if let right = facingPage {
            right.frame = CGRect(x: columnWidth + 24, y: bounds.minY, width: columnWidth, height: bounds.height)
            let showsContinuation = page.secondOffset == nil && NSMaxRange(page.glyphRange) == layoutManager.numberOfGlyphs
                && continuationText != nil
            if showsContinuation != facingContinuation {
                right.attributedText = showsContinuation ? continuationText : attributedText
                if let drawingColor { right.updateDrawingColor(drawingColor, force: true) }
                right.invalidatePagination()
                facingContinuation = showsContinuation
            }
            right.isHidden = page.secondOffset == nil && !showsContinuation
            if let offset = page.secondOffset ?? (showsContinuation ? 0 : nil) {
                right.layoutIfNeeded()
                right.updatePagination()
                right.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                right.updatePageMask()
                path.append(UIBezierPath(rect: CGRect(x: columnWidth + 24, y: textContainerInset.top,
                                                      width: columnWidth, height: bounds.height)))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pageMask.frame = bounds
        pageMask.path = path.cgPath
        layer.mask = pageMask
        CATransaction.commit()
        updateSpeechControls()
    }

    func drawPageText(in context: CGContext) {
        guard !pages.isEmpty else { return }
        let page = pages[ReaderTextPagination.index(at: contentOffset.y, pages: pages)]
        let height = min(max(page.offset + page.visibleHeight - contentOffset.y, 0), bounds.height)
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: textContainerInset.top, width: columnWidth, height: height))
        let origin = CGPoint(x: textContainerInset.left, y: textContainerInset.top - contentOffset.y)
        layoutManager.drawBackground(forGlyphRange: page.glyphRange, at: origin)
        layoutManager.drawGlyphs(forGlyphRange: page.glyphRange, at: origin)
        context.restoreGState()
        if let right = facingPage, !right.isHidden {
            context.saveGState()
            context.translateBy(x: columnWidth + 24, y: 0)
            right.drawPageText(in: context)
            context.restoreGState()
        }
    }

    override func layoutSubviews() {
        guard !isUpdatingLayout else { return }
        isUpdatingLayout = true
        updateColumnWidth()
        super.layoutSubviews()
        isUpdatingLayout = false
        guard !isUpdatingPagination else { return }
        let changed = updatePagination()
        guard bounds.width > 0, bounds.height > 0,
              changed || bounds.size != reportedSize || contentSize != reportedContentSize else { return }
        reportedSize = bounds.size
        reportedContentSize = contentSize
        onLayout?(self)
    }
}
