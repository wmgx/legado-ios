import CoreText
import SwiftUI
import UIKit

// 分页数据、页面渲染与翻页动画状态
struct ReaderTextPage {
    let glyphRange: NSRange
    let offset: CGFloat
    let visibleHeight: CGFloat
    var secondOffset: CGFloat?
}

struct ReaderPageGeometry: Equatable {
    let width: CGFloat
    let padding: CGFloat
    let height: CGFloat
    let scale: CGFloat
}

private let readerLineWidth = NSAttributedString.Key("readerNarrowLine")

final class ReaderLineContainer: NSTextContainer {
    override var isSimpleRectangularTextContainer: Bool { false }

    override func lineFragmentRect(forProposedRect proposedRect: CGRect, at characterIndex: Int,
                                   writingDirection baseWritingDirection: NSWritingDirection,
                                   remaining remainingRect: UnsafeMutablePointer<CGRect>?) -> CGRect {
        var rect = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex,
                                          writingDirection: baseWritingDirection, remaining: remainingRect)
        if let storage = layoutManager?.textStorage, characterIndex < storage.length,
           let width = storage.attribute(readerLineWidth, at: characterIndex, effectiveRange: nil) as? CGFloat {
            rect.size.width = min(rect.width, width + lineFragmentPadding * 2)
        }
        return rect
    }
}

@MainActor
enum ReaderPageRenderer {
    static func render(_ view: ReaderLayoutTextView, color: UIColor, image: UIImage? = nil,
                       imageFrame: CGRect = .zero, tiled: Bool = false) -> UIImageView? {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        view.updatePagination()
        return render(size: view.bounds.size, scale: max(view.traitCollection.displayScale, 1),
                      color: color, image: image, imageFrame: imageFrame, tiled: tiled) { context in
            view.drawPageText(in: context)
        }
    }

    static func render(size: CGSize, scale: CGFloat, color: UIColor, image: UIImage?,
                       imageFrame: CGRect, tiled: Bool = false, draw: (CGContext) -> Void) -> UIImageView {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let bitmap = UIGraphicsImageRenderer(size: size, format: format).image { context in
            (color.cgColor.alpha > 0 ? color : .systemBackground).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if let image, image.size.width > 0, image.size.height > 0 {
                let frame = imageFrame.isEmpty ? CGRect(origin: .zero, size: size) : imageFrame
                if tiled {
                    image.resizableImage(withCapInsets: .zero, resizingMode: .tile).draw(in: frame)
                } else {
                    let scale = max(frame.width / image.size.width, frame.height / image.size.height)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                          width: size.width, height: size.height))
                }
            }
            draw(context.cgContext)
        }
        let page = UIImageView(image: bitmap)
        page.isOpaque = true
        page.isUserInteractionEnabled = false
        return page
    }
}

enum ReaderPageTurnState: Equatable {
    case idle
    case waiting(contentKey: Int, offset: CGFloat, direction: Int)
    case animating

    var isBusy: Bool { self != .idle }

    mutating func begin(contentKey: Int, offset: CGFloat) -> Int? {
        guard case let .waiting(source, sourceOffset, direction) = self,
              source != contentKey || abs(sourceOffset - offset) > 0.001 else { return nil }
        self = .animating
        return direction
    }
}

@MainActor
final class ReaderPageTransition {
    private(set) var state = ReaderPageTurnState.idle
    private var cover: UIView?
    private weak var livePage: UIView?
    private(set) var animator: UIViewPropertyAnimator?
    private var usesTwoPages = false

    func prepare(_ direction: Int, sourceKey: Int, in view: UIView, render: () -> UIImageView?) {
        if case let .waiting(source, offset, _) = state, source == sourceKey, abs(offset - view.bounds.minY) < 0.001 {
            state = .waiting(contentKey: sourceKey, offset: offset, direction: direction)
            return
        }
        cancel()
        guard let host = view.superview, let page = render() else { return }
        let cover = UIView(frame: view.convert(view.bounds, to: host))
        cover.isUserInteractionEnabled = false
        cover.clipsToBounds = true
        page.frame = cover.bounds
        cover.addSubview(page)
        host.addSubview(cover)
        self.cover = cover
        livePage = view
        usesTwoPages = (view as? ReaderLayoutTextView)?.usesTwoPages == true
        state = .waiting(contentKey: sourceKey, offset: view.bounds.minY, direction: direction)
    }

    func finish(contentKey: Int, offset: CGFloat, style: Int, prepared: Bool = false, render: () -> UIImageView?) {
        guard let cover, let direction = state.begin(contentKey: contentKey, offset: offset) else { return }
        guard let oldPage = cover.subviews.first as? UIImageView, let newPage = render() else { cancel(); return }
        newPage.frame = cover.bounds
        newPage.isUserInteractionEnabled = false
        cover.addSubview(newPage)
        let completion: (Bool) -> Void = { [weak self, weak cover] _ in
            guard let self, let cover, self.cover === cover else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let page = self.livePage as? ReaderLayoutTextView {
                page.layoutIfNeeded()
                page.layoutManager.ensureLayout(for: page.textContainer)
                page.layer.displayIfNeeded()
            }
            self.cancel()
            CATransaction.commit()
        }
        let animator: UIViewPropertyAnimator
        if usesTwoPages, style == 2 {
            oldPage.isHidden = true
            let midpoint = cover.bounds.width / 2
            func half(_ page: UIImageView, right: Bool) -> UIView {
                let half = UIView(frame: CGRect(x: right ? midpoint : 0, y: 0,
                                               width: midpoint, height: cover.bounds.height))
                half.layer.contents = page.image?.cgImage
                half.layer.contentsRect = CGRect(x: right ? 0.5 : 0, y: 0, width: 0.5, height: 1)
                half.layer.contentsScale = page.image?.scale ?? 1
                half.layer.isDoubleSided = false
                cover.addSubview(half)
                return half
            }
            _ = half(oldPage, right: direction < 0)
            let front = half(oldPage, right: direction > 0)
            let back = half(newPage, right: direction < 0)
            for face in [front, back] {
                face.layer.shadowColor = UIColor.black.cgColor
                face.layer.shadowOpacity = 0.18
                face.layer.shadowRadius = 8
                face.layer.shadowOffset = .zero
                face.layer.shadowPath = UIBezierPath(rect: face.bounds).cgPath
            }
            front.layer.anchorPoint = CGPoint(x: direction > 0 ? 0 : 1, y: 0.5)
            back.layer.anchorPoint = CGPoint(x: direction > 0 ? 1 : 0, y: 0.5)
            front.layer.position = CGPoint(x: midpoint, y: cover.bounds.midY)
            back.layer.position = front.layer.position
            var perspective = CATransform3DIdentity
            perspective.m34 = -1 / max(cover.bounds.width * 2, 1000)
            cover.layer.sublayerTransform = perspective
            // Exactly 180 degrees leaves the shortest rotation direction ambiguous.
            let angle: CGFloat = (direction > 0 ? -1 : 1) * (.pi - 0.001)
            back.transform3D = CATransform3DMakeRotation(-angle, 0, 1, 0)
            animator = UIViewPropertyAnimator(duration: 0.5, curve: .easeInOut) {
                front.transform3D = CATransform3DMakeRotation(angle, 0, 1, 0)
                back.transform3D = CATransform3DIdentity
            }
        } else {
            let distance = CGFloat(direction) * cover.bounds.width
            switch style {
            case 0, 1:
                if style == 0, direction > 0 { cover.insertSubview(newPage, belowSubview: oldPage) }
                else { newPage.transform = CGAffineTransform(translationX: distance, y: 0) }
                animator = UIViewPropertyAnimator(duration: 0.3, curve: prepared && style == 0 ? .easeOut : .easeInOut) {
                    if style == 1 || direction > 0 { oldPage.transform = CGAffineTransform(translationX: -distance, y: 0) }
                    newPage.transform = .identity
                }
            case 2:
                newPage.isHidden = true
                UIView.transition(with: cover, duration: 0.38,
                                  options: direction > 0 ? .transitionCurlUp : .transitionCurlDown,
                                  animations: { oldPage.isHidden = true; newPage.isHidden = false }, completion: completion)
                return
            default:
                completion(true)
                return
            }
        }
        animator.addCompletion { _ in completion(true) }
        self.animator = animator
        animator.startAnimation()
    }

    func cancel() {
        let oldCover = cover
        cover = nil
        livePage = nil
        state = .idle
        usesTwoPages = false
        if animator?.state == .active { animator?.stopAnimation(true) }
        animator = nil
        oldCover?.layer.removeAllAnimations()
        oldCover?.removeFromSuperview()
    }
}

@MainActor
enum ReaderTextPagination {
    static func pages(in view: UITextView, scale: CGFloat? = nil) -> [ReaderTextPage] {
        pages(manager: view.layoutManager, container: view.textContainer,
              height: max(view.bounds.height - view.textContainerInset.top - view.textContainerInset.bottom, 1),
              scale: scale ?? max(view.traitCollection.displayScale, 1))
    }

    static func pages(manager: NSLayoutManager, container: NSTextContainer, height: CGFloat, scale: CGFloat = 1) -> [ReaderTextPage] {
        manager.ensureLayout(for: container)
        let text = (manager.textStorage?.string ?? "") as NSString
        var lines: [(range: NSRange, bounds: CGRect, blank: Bool)] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, used, _, range, _ in
            var bounds = rect
            if !used.isEmpty { bounds = bounds.union(used) }
            let ink = manager.boundingRect(forGlyphRange: range, in: container)
            if !ink.isEmpty { bounds = bounds.union(ink) }
            let characters = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            let blank = text.substring(with: characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            lines.append((range, bounds, blank))
        }
        // Trailing empty paragraphs have no visible text and must not add a blank page.
        while lines.last?.blank == true { lines.removeLast() }
        guard !lines.isEmpty else {
            return [.init(glyphRange: NSRange(location: 0, length: manager.numberOfGlyphs), offset: 0, visibleHeight: 0)]
        }
        var pages: [ReaderTextPage] = []
        var start = 0
        var offset: CGFloat = 0
        var bottom: CGFloat = 0
        for (index, line) in lines.enumerated() {
            if index > start, line.bounds.maxY - offset > height {
                let first = lines[start].range.location
                pages.append(.init(glyphRange: NSRange(location: first, length: line.range.location - first),
                                   offset: offset, visibleHeight: min(ceil((bottom - offset) * scale) / scale, height)))
                start = index
                offset = floor(line.bounds.minY * scale) / scale
            }
            bottom = line.bounds.maxY
        }
        let first = lines[start].range.location
        pages.append(.init(glyphRange: NSRange(location: first, length: manager.numberOfGlyphs - first),
                           offset: offset, visibleHeight: min(ceil(max(bottom - offset, 0) * scale) / scale, height)))
        return pages
    }

    static func index(at offset: CGFloat, pages: [ReaderTextPage]) -> Int {
        var low = 0, high = pages.count
        while low < high {
            let middle = (low + high) / 2
            if pages[middle].offset <= offset + 0.001 { low = middle + 1 }
            else { high = middle }
        }
        return max(low - 1, 0)
    }

    static func index(containing glyph: Int, pages: [ReaderTextPage]) -> Int {
        pages.firstIndex(where: { NSLocationInRange(glyph, $0.glyphRange) }) ?? max(pages.count - 1, 0)
    }
}

@MainActor
struct ReaderTypography {
    let cell: CGFloat
    let bodyAttributes: [NSAttributedString.Key: Any]
    private let kern: CGFloat
    private let em: CGFloat
    private let headingAttributes: [NSAttributedString.Key: Any]
    private let headingTopSpacing: CGFloat

    static func gridAlignedWidth(available: CGFloat, cell: CGFloat) -> (width: CGFloat, inset: CGFloat) {
        let tolerance = min(4, 0.2 * cell)
        let count = floor((available + tolerance) / cell)
        guard count > 0 else { return (max(available, 1), 0) }
        let width = min(count * cell + 0.5, available + 4)
        return (width, (available - width) / 2)
    }

    init(configuration c: ReaderTextView) {
        let weight: UIFont.Weight = switch c.fontWeight { case 1: .bold; case 2: .light; default: .regular }
        let font = ReaderFontStore.font(at: c.fontPath, size: CGFloat(c.fontSize), weight: c.fontWeight)
            ?? (c.fontWeight == 0 ? (UIFont(name: "STSongti-SC-Regular", size: CGFloat(c.fontSize))
                ?? UIFont.systemFont(ofSize: CGFloat(c.fontSize))) : UIFont.systemFont(ofSize: CGFloat(c.fontSize), weight: weight))
        kern = CGFloat(c.letterSpacing * c.fontSize)
        em = ("国" as NSString).size(withAttributes: [.font: font]).width
        cell = em + kern
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = CGFloat(c.lineSpacing)
        paragraph.paragraphSpacing = CGFloat(c.paragraphSpacing)
        paragraph.firstLineHeadIndent = CGFloat(c.paragraphIndent.count) * cell
        paragraph.lineBreakStrategy = []
        paragraph.alignment = c.fullJustify ? .justified : .natural
        var body: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: c.foregroundColor, .paragraphStyle: paragraph
        ]
        if c.underlineMode != 0 {
            var underline = NSUnderlineStyle.single
            if c.underlineMode == 2 { underline.insert(.patternDash) }
            body[.underlineStyle] = underline.rawValue
            body[.underlineColor] = c.foregroundColor
        }
        bodyAttributes = body
        let headingFont = ReaderFontStore.font(at: c.fontPath, size: CGFloat(max(5, c.fontSize + c.titleSize)), weight: c.fontWeight)
            ?? UIFont.systemFont(ofSize: CGFloat(max(5, c.fontSize + c.titleSize)), weight: weight)
        let heading = NSMutableParagraphStyle()
        heading.alignment = c.titleMode == 1 ? .center : .left
        headingTopSpacing = CGFloat(c.titleTopSpacing)
        heading.paragraphSpacing = CGFloat(c.titleBottomSpacing)
        headingAttributes = [.font: headingFont, .foregroundColor: c.foregroundColor, .paragraphStyle: heading]
    }

    func body(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: ReaderTextRules.displayText(text), attributes: bodyAttributes)
        Self.applySpacing(to: result, kern: kern, em: em)
        return result
    }

    static func applySpacing(to text: NSMutableAttributedString, kern: CGFloat, em: CGFloat) {
        let string = text.string
        var offset = 0
        var previous: Character?
        for index in string.indices {
            let character = string[index]
            let nextIndex = string.index(after: index)
            let next = nextIndex < string.endIndex ? string[nextIndex] : "\n"
            let width = character.utf16.count
            let spacing = ReaderTextRules.spacing(after: character, before: next, previous: previous, kern: kern, em: em)
            if spacing != 0 {
                text.addAttribute(.kern, value: spacing, range: NSRange(location: offset, length: width))
            }
            offset += width
            previous = character
        }
    }

    static func fitLineEndPunctuation(in text: NSMutableAttributedString, layout: ReaderLayoutTextView) {
        guard layout.pageGeometry.width > 0, text.length > 0 else { return }
        let original = NSAttributedString(attributedString: text)
        let manager = layout.layoutManager
        let container = layout.textContainer
        func relayout() {
            layout.attributedText = text
            manager.ensureLayout(for: container)
        }
        relayout()
        var compressed = Set<NSRange>()
        // A squeeze moves later breaks. Bound the number of attempts on the main thread.
        for _ in 0..<3 {
            let edits = squeezeLineEnds(in: text, original: original, manager: manager, padding: container.lineFragmentPadding)
            guard !edits.isEmpty else { relayout(); break }
            compressed.formUnion(edits)
            relayout()
        }
        let string = text.string as NSString
        // A successful fit can admit one more glyph, turning a proposed end mark into an interior mark.
        while !compressed.isEmpty {
            var trailingMarks = Set<NSRange>()
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, glyphs, _ in
                let line = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                var end = NSMaxRange(line)
                while end > line.location {
                    let range = string.rangeOfComposedCharacterSequence(at: end - 1)
                    guard let mark = string.substring(with: range).first,
                          mark.isWhitespace || ReaderTextRules.forbiddenStart.contains(mark) else { break }
                    if compressed.contains(range) { trailingMarks.insert(range) }
                    end = range.location
                }
            }
            let interior = compressed.subtracting(trailingMarks)
            guard !interior.isEmpty else { break }
            for range in interior {
                if let kern = original.attribute(.kern, at: range.location, effectiveRange: nil) {
                    text.addAttribute(.kern, value: kern, range: range)
                } else {
                    text.removeAttribute(.kern, range: range)
                }
            }
            compressed.subtract(interior)
            relayout()
        }
    }

    private static func squeezeLineEnds(in text: NSMutableAttributedString, original: NSAttributedString,
                                        manager: NSLayoutManager, padding: CGFloat) -> [NSRange] {
        let string = text.string as NSString
        var edits: [(NSRange, CGFloat)] = []
        var longLines: [(NSRange, CGFloat)] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, used, _, glyphs, _ in
            let line = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let end = NSMaxRange(line)
            guard line.length > 0,
                  let style = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle,
                  style.alignment == .justified else { return }
            if end < string.length,
               let font = text.attribute(.font, at: end, effectiveRange: nil) as? UIFont {
                let lookahead = string.substring(with: NSRange(location: end, length: min(60, string.length - end)))
                if lookahead.range(of: #"^[（(]?[A-Za-z][A-Za-z0-9_./:-]{4,}"#, options: .regularExpression) != nil {
                    let natural = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text.attributedSubstring(from: line)), nil, nil, nil)
                    let em = ("国" as NSString).size(withAttributes: [.font: font]).width
                    if used.width - natural > 2.5 * em {
                        longLines.append((string.rangeOfComposedCharacterSequence(at: line.location),
                                          natural + used.minX - rect.minX + 0.5))
                    }
                }
            }
            guard end < string.length,
                  !string.substring(with: line).hasSuffix("\n"),
                  let font = text.attribute(.font, at: end, effectiveRange: nil) as? UIFont else { return }
            let em = ("国" as NSString).size(withAttributes: [.font: font]).width
            let first = string.rangeOfComposedCharacterSequence(at: end)
            guard let mark = string.substring(with: first).first else { return }
            var candidateEnd = end
            if !ReaderTextRules.forbiddenStart.contains(mark) {
                // The native breaker may already have pushed a Han glyph out
                // with its punctuation. Try fitting that group before accepting the break.
                let start = ReaderTextRules.forbiddenEnd.contains(mark) ? NSMaxRange(first) : end
                guard start < string.length else { return }
                let base = string.rangeOfComposedCharacterSequence(at: start)
                guard string.substring(with: base).unicodeScalars.first?.properties.isIdeographic == true else { return }
                candidateEnd = NSMaxRange(base)
            }
            let beforeMarks = candidateEnd
            while candidateEnd < string.length {
                let next = string.rangeOfComposedCharacterSequence(at: candidateEnd)
                guard let character = string.substring(with: next).first,
                      ReaderTextRules.forbiddenStart.contains(character) else { break }
                candidateEnd = NSMaxRange(next)
            }
            guard candidateEnd > beforeMarks else { return }
            let combined = NSRange(location: line.location, length: candidateEnd - line.location)
            let natural = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text.attributedSubstring(from: combined)), nil, nil, nil)
            let available = rect.maxX - max(used.minX, rect.minX + padding) - padding
            var needed = natural - available
            var candidateEdits: [(NSRange, CGFloat)] = []
            var position = NSMaxRange(combined)
            while position > beforeMarks {
                let range = string.rangeOfComposedCharacterSequence(at: position - 1)
                position = range.location
                let character = string.substring(with: range)
                guard let punctuation = character.first, ReaderTextRules.isFullWidthPunctuation(punctuation),
                      !ReaderTextRules.forbiddenEnd.contains(punctuation) else { continue }
                let kern = (text.attribute(.kern, at: position, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                let originalKern = (original.attribute(.kern, at: position, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                if let following = UnicodeScalar(string.character(at: min(NSMaxRange(range), string.length - 1))).map(Character.init),
                   ReaderTextRules.isFullWidthPunctuation(following) { continue }
                let remaining = max(0, kern - originalKern + em / 2)
                let compression = remaining
                guard compression > 0.01 else { continue }
                candidateEdits.append((range, kern - compression))
                needed -= compression
            }
            if needed <= 0.01 { edits.append(contentsOf: candidateEdits) }
        }
        for (range, width) in longLines { text.addAttribute(readerLineWidth, value: width, range: range) }
        for (range, value) in edits { text.addAttribute(.kern, value: value, range: range) }
        return edits.map { $0.0 }
    }

    func heading(_ text: String) -> NSAttributedString {
        let title = NSAttributedString(string: text, attributes: headingAttributes)
        guard !text.isEmpty, headingTopSpacing > 0 else { return title }
        // TextKit ignores spacing before the first paragraph in a chapter.
        let spacing = NSMutableParagraphStyle()
        spacing.minimumLineHeight = headingTopSpacing
        spacing.maximumLineHeight = headingTopSpacing
        let result = NSMutableAttributedString(string: "\n", attributes: [.paragraphStyle: spacing])
        result.append(title)
        return result
    }
}
