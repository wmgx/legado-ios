import SwiftUI
import UIKit

// 分页数据、页面渲染与翻页动画状态
struct ReaderTextPage {
    let glyphRange: NSRange
    let offset: CGFloat
    let visibleHeight: CGFloat
    var secondOffset: CGFloat?
}

@MainActor
enum ReaderPageRenderer {
    static func render(_ view: ReaderLayoutTextView, color: UIColor, image: UIImage? = nil,
                       imageFrame: CGRect = .zero) -> UIImageView? {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        view.updatePagination()
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(view.traitCollection.displayScale, 1)
        format.opaque = true
        let bitmap = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { context in
            (color.cgColor.alpha > 0 ? color : .systemBackground).setFill()
            context.fill(CGRect(origin: .zero, size: view.bounds.size))
            if let image, image.size.width > 0, image.size.height > 0 {
                let frame = imageFrame.isEmpty ? CGRect(origin: .zero, size: view.bounds.size) : imageFrame
                let scale = max(frame.width / image.size.width, frame.height / image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                      width: size.width, height: size.height))
            }
            view.drawPageText(in: context.cgContext)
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
        usesTwoPages = (view as? ReaderLayoutTextView)?.usesTwoPages == true
        state = .waiting(contentKey: sourceKey, offset: view.bounds.minY, direction: direction)
    }

    func finish(contentKey: Int, offset: CGFloat, style: Int, render: () -> UIImageView?) {
        guard let cover, let direction = state.begin(contentKey: contentKey, offset: offset) else { return }
        guard let oldPage = cover.subviews.first as? UIImageView, let newPage = render() else { cancel(); return }
        newPage.frame = cover.bounds
        cover.addSubview(newPage)
        let completion: (Bool) -> Void = { [weak self, weak cover] _ in
            guard let self, let cover, self.cover === cover else { return }
            self.cancel()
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
                animator = UIViewPropertyAnimator(duration: 0.3, curve: .easeInOut) {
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
    static func pages(in view: UITextView) -> [ReaderTextPage] {
        pages(manager: view.layoutManager, container: view.textContainer,
              height: max(view.bounds.height - view.textContainerInset.top - view.textContainerInset.bottom, 1),
              scale: max(view.traitCollection.displayScale, 1))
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
