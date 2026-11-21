import SwiftUI
import UIKit

struct ReaderScrollView: UIViewRepresentable {
    let configuration: ReaderTextView
    let chapters: [ReaderScrollChapter]
    let resetID: Int
    let activeIndex: Int
    let loadingAhead: Bool
    let loadingBehind: Bool
    let onNeedChapters: (Int) -> Void
    let onPositionChanged: (Int, Int) -> Void
    let onRetainChapters: (Set<Int>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ReaderScrollCollectionView {
        context.coordinator.makeView()
    }

    func updateUIView(_ view: ReaderScrollCollectionView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(view)
    }

    static func dismantleUIView(_ view: ReaderScrollCollectionView, coordinator: Coordinator) {
        coordinator.displayLink?.invalidate()
        view.viewportChanged = nil
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
                             UIGestureRecognizerDelegate {
        var parent: ReaderScrollView
        private(set) var blocks: [ReaderScrollBlock] = []
        private var chapterLayouts: [Int: ReaderScrollChapterLayout] = [:]
        private weak var view: ReaderScrollCollectionView?
        private weak var readerTap: UITapGestureRecognizer?
        private weak var selectionSwipe: UISwipeGestureRecognizer?
        private var tapStartedWithSelection = false
        var displayLink: CADisplayLink?
        private var lastTimestamp: CFTimeInterval = 0
        private var styleKey = ""
        private var viewportHeight: CGFloat = 0
        private var revision: Int?
        private var restored = false
        private var jumpKey: String?
        private var reporting = false
        private var applying = false
        private var requestedAhead: Int?
        private var requestedBehind: Int?
        private var wasLoadingAhead = false
        private var wasLoadingBehind = false
        private var lastPageKey = ""
        private var reachedEnd = false
        #if DEBUG
        private var decelerationInsertions = 0
        private var continuedDecelerations = 0
        private var interruptedDecelerations = 0
        private var awaitingDecelerationOffset: CGFloat?
        #endif

        init(parent: ReaderScrollView) { self.parent = parent }

        func makeView() -> ReaderScrollCollectionView {
            let collection = ReaderScrollCollectionView(frame: .zero, collectionViewLayout: ReaderContinuousLayout())
            collection.backgroundColor = parent.configuration.backgroundColor
            collection.contentInsetAdjustmentBehavior = .never
            collection.scrollsToTop = parent.configuration.scrollsToTop
            collection.alwaysBounceVertical = true
            collection.showsVerticalScrollIndicator = false
            collection.decelerationRate = .normal
            collection.dataSource = self
            collection.delegate = self
            collection.accessibilityIdentifier = "reader.continuous"
            collection.register(ReaderScrollCell.self, forCellWithReuseIdentifier: "text")
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            collection.addGestureRecognizer(tap)
            readerTap = tap
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismissSelectionSwipe))
            swipe.direction = [.left, .right]
            swipe.delegate = self
            collection.addGestureRecognizer(swipe)
            collection.panGestureRecognizer.require(toFail: swipe)
            selectionSwipe = swipe
            collection.viewportChanged = { [weak self, weak collection] in
                guard let self, let collection else { return }
                self.update(collection)
            }
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            view = collection
            return collection
        }

        func update(_ view: ReaderScrollCollectionView) {
            guard !applying, view.bounds.width > 0, view.bounds.height > 0 else { return }
            applying = true
            defer { applying = false }
            let config = parent.configuration
            view.scrollsToTop = config.scrollsToTop
            if wasLoadingAhead, !parent.loadingAhead { requestedAhead = nil }
            if wasLoadingBehind, !parent.loadingBehind { requestedBehind = nil }
            wasLoadingAhead = parent.loadingAhead
            wasLoadingBehind = parent.loadingBehind
            view.backgroundColor = config.backgroundColor
            view.loadingLabel.textColor = config.foregroundColor.withAlphaComponent(0.6)
            view.loadingLabel.text = parent.chapters.isEmpty ? "正在加载正文…"
                : (parent.loadingAhead ? "正在加载下一章，可继续阅读当前正文…" : parent.loadingBehind ? "正在加载上一章…" : nil)
            view.positionLoadingLabel()
            let reset = revision != parent.resetID
            if reset {
                revision = parent.resetID
                restored = false
                jumpKey = nil
                requestedAhead = nil
                requestedBehind = nil
                lastPageKey = ""
                chapterLayouts = [:]
            }
            let anchor = reset ? nil : captureAnchor()
            let newStyleKey = config.scrollTypographyKey + "|\(view.bounds.width)|\(config.usesTwoPages)|\(config.usesTwoPages ? view.bounds.height : 0)"
            let styleChanged = styleKey != newStyleKey
            let contentChanged = styleChanged || viewportHeight != view.bounds.height || parent.chapters.count != chapterLayouts.count
                || parent.chapters.contains { chapterLayouts[$0.id]?.chapter != $0 }
            if contentChanged || reset {
                let oldIDs = blocks.map(\.id)
                var layouts: [Int: ReaderScrollChapterLayout] = [:]
                for chapter in parent.chapters {
                    if !styleChanged, let cached = chapterLayouts[chapter.id], cached.chapter == chapter {
                        layouts[chapter.id] = cached
                    } else {
                        layouts[chapter.id] = ReaderScrollChapterLayout(
                            chapter: chapter, configuration: config, width: view.bounds.width, viewportHeight: view.bounds.height, scale: view.traitCollection.displayScale
                        )
                    }
                }
                let newBlocks = parent.chapters.flatMap { layouts[$0.id]?.blocks ?? [] }
                let layout = view.collectionViewLayout as! ReaderContinuousLayout
                let geometry = ReaderContinuousLayout.geometry(
                    blocks: newBlocks, width: view.bounds.width,
                    top: CGFloat(config.paddingTop), bottom: CGFloat(config.paddingBottom),
                    viewportHeight: view.bounds.height, scale: view.traitCollection.displayScale
                )
                let targetY = anchor.flatMap { lineRect(for: $0, blocks: newBlocks, frames: geometry.frames)?.minY }
                let correction = targetY.map { $0 - view.contentOffset.y } ?? 0
                let newIDs = newBlocks.map(\.id)
                let oldSet = Set(oldIDs), newSet = Set(newIDs)
                let deletions = oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) }.map { IndexPath(item: $0, section: 0) }
                let insertions = newIDs.indices.filter { !oldSet.contains(newIDs[$0]) }.map { IndexPath(item: $0, section: 0) }
                if !deletions.isEmpty { requestedAhead = nil; requestedBehind = nil }
                chapterLayouts = layouts
                styleKey = newStyleKey
                viewportHeight = view.bounds.height
                #if DEBUG
                let wasDecelerating = view.isDecelerating
                #endif
                UIView.performWithoutAnimation {
                    view.performBatchUpdates {
                        self.blocks = newBlocks
                        view.deleteItems(at: deletions)
                        view.insertItems(at: insertions)
                        // UIKit applies the geometry and anchor compensation together.
                        // Setting contentOffset here would cancel an in-flight deceleration.
                        layout.install(frames: geometry.frames, size: geometry.size, correction: correction)
                    }
                    view.layoutIfNeeded()
                }
                #if DEBUG
                if wasDecelerating, !insertions.isEmpty {
                    decelerationInsertions += 1
                    if view.isDecelerating { awaitingDecelerationOffset = view.contentOffset.y }
                    else { interruptedDecelerations += 1 }
                }
                #endif
                for cell in view.visibleCells {
                    guard let cell = cell as? ReaderScrollCell,
                          let index = view.indexPath(for: cell)?.item, blocks.indices.contains(index) else { continue }
                    cell.canvas.block = blocks[index]
                }
                reachedEnd = false
            }
            if !restored, let chapter = chapterLayouts[parent.activeIndex] {
                restored = true
                seek(chapter: chapter.chapter.id, position: config.requestedPosition, includeHeading: config.requestedPosition == 0)
            }
            if let position = config.jumpPosition ?? config.speechFollowPosition {
                let followsSpeech = config.jumpPosition == nil
                let key = "\(parent.activeIndex):\(position):\(followsSpeech)"
                if jumpKey != key {
                    jumpKey = key
                    let anchor = Anchor(chapter: parent.activeIndex, position: position, inHeading: false, screenY: 0)
                    let layout = view.collectionViewLayout as! ReaderContinuousLayout
                    let line = lineRect(for: anchor, blocks: blocks, frames: layout.frames)
                    let visible = line.map { $0.maxY > view.bounds.minY && $0.minY < view.bounds.maxY } ?? false
                    if !followsSpeech {
                        seek(chapter: parent.activeIndex, position: position, includeHeading: position == 0)
                    } else if !visible, let y = line?.minY {
                        // 朗读跟随：正在读的行刚滑出屏幕时，平滑滚动让它停在上方约 1/4 处，而不是瞬间跳到段首顶格。
                        let near = y >= view.bounds.minY - view.bounds.height && y < view.bounds.maxY + view.bounds.height
                        let maximum = max(layout.collectionViewContentSize.height - view.bounds.height, 0)
                        let target = min(max(y - view.bounds.height * 0.25, 0), maximum)
                        view.setContentOffset(CGPoint(x: 0, y: target), animated: near)
                    }
                }
            } else { jumpKey = nil }
            for case let cell as ReaderScrollCell in view.visibleCells {
                cell.canvas.configureSpeech(config)
            }
            scheduleReport()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { blocks.count }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "text", for: indexPath) as! ReaderScrollCell
            cell.canvas.onAddPurification = parent.configuration.onAddPurification
            cell.canvas.block = blocks[indexPath.item]
            cell.canvas.configureSpeech(parent.configuration)
            return cell
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !applying else { return }
            #if DEBUG
            if let offset = awaitingDecelerationOffset, scrollView.isDecelerating,
               abs(scrollView.contentOffset.y - offset) > 0.5 {
                continuedDecelerations += 1
                awaitingDecelerationOffset = nil
            }
            #endif
            view?.positionLoadingLabel()
            scheduleReport()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            parent.configuration.onManualNavigation?()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { scheduleReport() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scheduleReport() }

        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            guard parent.configuration.scrollsToTop else { return false }
            seek(chapter: parent.activeIndex, position: 0, includeHeading: true)
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === readerTap || otherGestureRecognizer === readerTap
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let selected = view?.visibleCells.contains { ($0 as? ReaderScrollCell)?.canvas.hasSelection == true } == true
            if gestureRecognizer === selectionSwipe { return selected }
            tapStartedWithSelection = selected
            gestureRecognizer.cancelsTouchesInView = selected
            if selected { return true }
            var target = touch.view
            while let view = target {
                if view is UIControl { return false }
                target = view.superview
            }
            return true
        }

        private func scheduleReport() {
            guard !reporting else { return }
            reporting = true
            let scheduledRevision = parent.resetID
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reporting = false
                guard self.parent.resetID == scheduledRevision else { self.scheduleReport(); return }
                self.reportViewport()
            }
        }

        private func reportViewport() {
            guard let view, restored, let anchor = captureAnchor(),
                  let chapter = chapterLayouts[anchor.chapter] else { return }
            parent.onPositionChanged(anchor.chapter, anchor.position)
            let config = parent.configuration
            let layout = view.collectionViewLayout as! ReaderContinuousLayout
            // While following speech, a visible neighboring chapter cannot replace the active chapter's ranges.
            if anchor.chapter == parent.activeIndex {
                let ranges = chapter.pageRanges(height: max(view.bounds.height, 1), scale: max(view.traitCollection.displayScale, 1))
                let total = max(ranges.count, 1)
                let page = ranges.firstIndex(where: { anchor.position < NSMaxRange($0) }).map { $0 + 1 } ?? total
                if config.currentPage != page { config.currentPage = page }
                if config.totalPages != total { config.totalPages = total }
                if config.pageRanges != ranges { config.pageRanges = ranges }
                let key = "\(anchor.chapter):\(page)"
                if lastPageKey != key { lastPageKey = key; config.onPageChanged() }
            }
            let runway = view.bounds.height * 3
            if let last = parent.chapters.last, layout.collectionViewContentSize.height - view.bounds.maxY < runway,
               requestedAhead != last.id {
                requestedAhead = last.id
                parent.onNeedChapters(1)
            }
            if let first = parent.chapters.first, view.contentOffset.y < runway, requestedBehind != first.id {
                requestedBehind = first.id
                parent.onNeedChapters(-1)
            }
            if !view.isDragging, !view.isDecelerating, parent.chapters.count > 12 {
                let retainedRect = view.bounds.insetBy(dx: 0, dy: -view.bounds.height * 6)
                let visible = blocks.indices.filter { layout.frames[$0].intersects(retainedRect) }
                let indices = Set(visible.map { blocks[$0].chapter.chapter.id })
                let ordered = parent.chapters.map(\.id)
                if let lo = ordered.firstIndex(where: { indices.contains($0) }),
                   let hi = ordered.lastIndex(where: { indices.contains($0) }) {
                    let keep = Set(ordered[max(lo - 2, 0)...min(hi + 2, ordered.count - 1)])
                    if keep.count < ordered.count { parent.onRetainChapters(keep) }
                }
            }
            #if DEBUG
            view.accessibilityValue = "chapter=\(anchor.chapter) position=\(anchor.position) offset=\(Int(view.contentOffset.y)) chapters=\(parent.chapters.count) decelInsertions=\(decelerationInsertions) continued=\(continuedDecelerations) interrupted=\(interruptedDecelerations)"
            #endif
        }

        private struct Anchor {
            let chapter: Int
            let position: Int
            let inHeading: Bool
            let screenY: CGFloat
        }

        private func captureAnchor() -> Anchor? {
            guard let view, !blocks.isEmpty else { return nil }
            let layout = view.collectionViewLayout as! ReaderContinuousLayout
            // The reading position starts below the configured top padding.
            // Preserve that reference point when earlier chapters are inserted.
            let y = max(view.contentOffset.y + CGFloat(max(parent.configuration.paddingTop, 0)),
                        layout.frames.first?.minY ?? 0)
            let scale = max(view.traitCollection.displayScale, 1)
            guard let row = layout.row(at: (y * scale).rounded() / scale) else { return nil }
            let block = blocks[row], chapter = block.chapter
            let localY = max(y - layout.frames[row].minY, 0) + block.top
            let glyph = chapter.manager.glyphIndex(for: CGPoint(x: 0, y: localY + 0.5), in: chapter.container)
            let firstRange = block.secondGlyphRange.map { NSRange(location: block.glyphRange.location, length: $0.location - block.glyphRange.location) } ?? block.glyphRange
            let safeGlyph = min(max(glyph, firstRange.location), max(NSMaxRange(firstRange) - 1, 0))
            let character = chapter.manager.characterIndexForGlyph(at: safeGlyph)
            let inHeading = character < chapter.bodyStart
            let lineY = inHeading ? 0 : chapter.manager.lineFragmentRect(forGlyphAt: safeGlyph, effectiveRange: nil).minY
            return Anchor(
                chapter: chapter.chapter.id,
                position: min(max(character - chapter.bodyStart, 0), chapter.chapter.content.utf16.count),
                inHeading: inHeading,
                screenY: layout.frames[row].minY + lineY - block.top - view.contentOffset.y
            )
        }

        private func lineRect(for anchor: Anchor, blocks: [ReaderScrollBlock], frames: [CGRect]) -> CGRect? {
            guard let chapter = blocks.first(where: { $0.chapter.chapter.id == anchor.chapter })?.chapter else { return nil }
            let character = anchor.inHeading ? 0 : ReaderPositionResolver.renderedLocation(
                position: anchor.position, prefixLength: chapter.bodyStart, renderedLength: chapter.storage.length
            )
            let glyph = chapter.manager.glyphIndexForCharacter(at: character)
            guard let row = blocks.firstIndex(where: {
                $0.chapter.chapter.id == anchor.chapter && NSLocationInRange(glyph, $0.glyphRange)
            }) else { return nil }
            let line = chapter.manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let block = blocks[row]
            let top = block.secondGlyphRange.map { NSLocationInRange(glyph, $0) } == true ? block.secondTop : block.top
            return line.offsetBy(dx: 0, dy: frames[row].minY - top - anchor.screenY)
        }

        private func seek(chapter: Int, position: Int, includeHeading: Bool) {
            guard let view else { return }
            let layout = view.collectionViewLayout as! ReaderContinuousLayout
            let anchor = Anchor(chapter: chapter, position: max(position, 0), inHeading: includeHeading, screenY: 0)
            guard let y = lineRect(for: anchor, blocks: blocks, frames: layout.frames)?.minY else { return }
            let maximum = max(layout.collectionViewContentSize.height - view.bounds.height, 0)
            view.setContentOffset(CGPoint(x: 0, y: min(max(y, 0), maximum)), animated: false)
        }

        @objc private func dismissSelectionSwipe() {
            view?.visibleCells.forEach { ($0 as? ReaderScrollCell)?.canvas.dismissSelection() }
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            if tapStartedWithSelection {
                dismissSelectionSwipe()
                return
            }
            guard let view, !view.isDragging, !view.isDecelerating,
                  !view.visibleCells.contains(where: { ($0 as? ReaderScrollCell)?.canvas.hasSelection == true }) else { return }
            let point = gesture.location(in: view)
            if let row = (view.collectionViewLayout as? ReaderContinuousLayout)?.row(at: point.y),
               blocks[row].chapter.chapter.error != nil {
                parent.configuration.onTapAction(0)
                return
            }
            let x = point.x - view.bounds.minX, y = point.y - view.bounds.minY
            let c = parent.configuration
            let index = ReaderTapZones.index(x: x, y: y, size: view.bounds.size, x1: c.tapX1, x2: c.tapX2, y1: c.tapY1, y2: c.tapY2)
            let column = index % 3
            let actions = parent.configuration.clickActions
            let action = index == 4 || (parent.configuration.usesTwoPages && column == 1) ? 0 : (actions.indices.contains(index) ? actions[index] : 0)
            if action == 1 || action == 2 {
                let bounds = view.bounds
                let distance = max(bounds.height - CGFloat(c.fontSize + c.lineSpacing), 1)
                let maximum = max(view.contentSize.height - bounds.height, 0)
                let target = min(max(view.contentOffset.y + (action == 1 ? distance : -distance), 0), maximum)
                if abs(target - view.contentOffset.y) > 0.5 {
                    c.onManualNavigation?()
                    view.setContentOffset(CGPoint(x: 0, y: target), animated: !UIAccessibility.isReduceMotionEnabled)
                } else {
                    scheduleReport()
                }
            } else if action != -1 {
                c.onTapAction(action)
            }
        }

        @objc private func step(_ link: CADisplayLink) {
            defer { lastTimestamp = link.timestamp }
            guard let view, lastTimestamp > 0, parent.configuration.isAutoReading,
                  !parent.configuration.isAutoReadPaused, !view.isDragging, !view.isDecelerating else { return }
            let elapsed = min(link.timestamp - lastTimestamp, 0.1)
            let maximum = max(view.contentSize.height - view.bounds.height, 0)
            let next = min(view.contentOffset.y + view.bounds.height / CGFloat(max(parent.configuration.secondsPerScreen, 1)) * elapsed, maximum)
            if next > view.contentOffset.y { view.setContentOffset(CGPoint(x: 0, y: next), animated: false) }
            if next >= maximum - 0.5, !reachedEnd {
                reachedEnd = true
                parent.configuration.onReachedEnd(parent.configuration.readerPosition)
            }
        }
    }
}

@MainActor
final class ReaderScrollCollectionView: UICollectionView {
    var viewportChanged: (() -> Void)?
    let loadingLabel = UILabel()
    private var viewportSize = CGSize.zero

    override init(frame: CGRect, collectionViewLayout layout: UICollectionViewLayout) {
        super.init(frame: frame, collectionViewLayout: layout)
        loadingLabel.font = .preferredFont(forTextStyle: .footnote)
        loadingLabel.adjustsFontForContentSizeCategory = true
        loadingLabel.textAlignment = .center
        loadingLabel.isUserInteractionEnabled = false
        addSubview(loadingLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionLoadingLabel()
        if viewportSize != bounds.size {
            viewportSize = bounds.size
            viewportChanged?()
        }
    }

    func positionLoadingLabel() {
        loadingLabel.frame = CGRect(x: 0, y: bounds.maxY - 28, width: bounds.width, height: 24)
        bringSubviewToFront(loadingLabel)
    }
}

@MainActor
final class ReaderContinuousLayout: UICollectionViewLayout {
    private(set) var frames: [CGRect] = []
    private var size = CGSize.zero
    override var collectionViewContentSize: CGSize { size }

    static func geometry(blocks: [ReaderScrollBlock], width: CGFloat, top: CGFloat, bottom: CGFloat, viewportHeight: CGFloat, scale: CGFloat) -> (frames: [CGRect], size: CGSize) {
        let scale = max(scale, 1)
        // Keep insertion offsets in whole physical pixels. UIKit rounds scroll
        // offsets, so fractional chapter heights otherwise accumulate drift.
        var pixels = (top * scale).rounded()
        let frames = blocks.map { block -> CGRect in
            let height = ceil(block.height * scale)
            let frame = CGRect(x: 0, y: pixels / scale, width: width, height: height / scale)
            pixels += height
            return frame
        }
        let finalChapter = blocks.last?.chapter.chapter.id
        let finalStart = blocks.indices.first(where: { blocks[$0].chapter.chapter.id == finalChapter })
            .map { frames[$0].minY } ?? top
        return (frames, CGSize(width: width, height: max(pixels / scale, finalStart + viewportHeight) + bottom))
    }

    func install(frames: [CGRect], size: CGSize, correction: CGFloat) {
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: correction)
        context.contentSizeAdjustment = CGSize(width: size.width - self.size.width, height: size.height - self.size.height)
        self.frames = frames
        self.size = size
        invalidateLayout(with: context)
    }

    func row(at y: CGFloat) -> Int? {
        guard !frames.isEmpty else { return nil }
        var low = 0, high = frames.count
        while low < high {
            let middle = (low + high) / 2
            if frames[middle].minY <= y { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let start = row(at: rect.minY) else { return [] }
        var result: [UICollectionViewLayoutAttributes] = []
        for row in start..<frames.count {
            if frames[row].minY > rect.maxY { break }
            if let attributes = layoutAttributesForItem(at: IndexPath(item: row, section: 0)) { result.append(attributes) }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard frames.indices.contains(indexPath.item) else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = frames[indexPath.item]
        return attributes
    }
}

@MainActor
struct ReaderScrollBlock {
    struct ID: Hashable { let chapter: Int; let firstGlyph: Int }
    let chapter: ReaderScrollChapterLayout
    let glyphRange: NSRange
    let top: CGFloat
    let height: CGFloat
    var secondGlyphRange: NSRange? = nil
    var secondTop: CGFloat = 0
    var id: ID { .init(chapter: chapter.chapter.id, firstGlyph: glyphRange.location) }
}

@MainActor
final class ReaderScrollChapterLayout {
    let chapter: ReaderScrollChapter
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    let container: NSTextContainer
    let bodyStart: Int
    let left: CGFloat
    let columnWidth: CGFloat
    private var fragments: [(range: NSRange, top: CGFloat, height: CGFloat, second: NSRange?, secondTop: CGFloat)] = []
    private var pageHeight: CGFloat = 0
    private var pageScale: CGFloat = 0
    private var cachedPageRanges: [NSRange] = []

    func pageRanges(height: CGFloat, scale: CGFloat) -> [NSRange] {
        if height != pageHeight || scale != pageScale {
            pageHeight = height; pageScale = scale
            let body = NSRange(location: bodyStart, length: chapter.content.utf16.count)
            cachedPageRanges = ReaderTextPagination.pages(manager: manager, container: container, height: height, scale: scale).compactMap { page in
                let characters = manager.characterRange(forGlyphRange: page.glyphRange, actualGlyphRange: nil)
                let range = NSIntersectionRange(characters, body)
                guard range.length > 0 else { return nil }
                return NSRange(location: range.location - bodyStart, length: range.length)
            }
        }
        return cachedPageRanges
    }
    var blocks: [ReaderScrollBlock] {
        fragments.map { .init(chapter: self, glyphRange: $0.range, top: $0.top, height: $0.height,
                             secondGlyphRange: $0.second, secondTop: $0.secondTop) }
    }

    init(chapter: ReaderScrollChapter, configuration: ReaderTextView, width: CGFloat, viewportHeight: CGFloat = 0, scale: CGFloat = 1) {
        self.chapter = chapter
        let typography = ReaderTypography(configuration: configuration)
        let baseLeft = CGFloat(configuration.paddingLeft) + 4
        let twoPages = configuration.usesTwoPages && viewportHeight > 0
        columnWidth = twoPages ? max((width - 24) / 2, 1) : width
        let available = columnWidth - baseLeft - CGFloat(configuration.paddingRight) - 4
        let grid = ReaderTypography.gridAlignedWidth(available: available, cell: typography.cell)
        left = baseLeft + grid.inset
        container = NSTextContainer(size: CGSize(width: grid.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let attributed = NSMutableAttributedString(string: "")
        if configuration.titleMode != 2, !chapter.title.isEmpty {
            attributed.append(typography.heading(chapter.title + "\n"))
        }
        bodyStart = attributed.length
        let body = chapter.error.map { "本章加载失败\n\n\($0)\n\n轻点打开阅读菜单。\n" } ?? (chapter.content.isEmpty ? "本章暂无正文\n" : chapter.content)
        attributed.append(NSAttributedString(string: body, attributes: typography.bodyAttributes))
        storage = NSTextStorage(attributedString: attributed)
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        if twoPages {
            let height = max(viewportHeight - CGFloat(configuration.paddingTop + configuration.paddingBottom), 1)
            let leaves = ReaderTextPagination.pages(manager: manager, container: container, height: height, scale: max(scale, 1))
            for index in stride(from: 0, to: leaves.count, by: 2) {
                let first = leaves[index]
                let second = index + 1 < leaves.count ? leaves[index + 1] : nil
                fragments.append((second.map { NSUnionRange(first.glyphRange, $0.glyphRange) } ?? first.glyphRange,
                                  first.offset, max(first.visibleHeight, second?.visibleHeight ?? 0, 1), second?.glyphRange, second?.offset ?? 0))
            }
            return
        }
        var startGlyph = 0
        var top: CGFloat = 0
        let count = manager.numberOfGlyphs
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: count)) { rect, _, _, range, _ in
            if rect.minY - top >= 1000, range.location > startGlyph {
                self.fragments.append((NSRange(location: startGlyph, length: range.location - startGlyph),
                                       top, rect.minY - top, nil, 0))
                startGlyph = range.location
                top = rect.minY
            }
        }
        let bottom = manager.usedRect(for: container).maxY + CGFloat(configuration.fontSize * 1.4)
        fragments.append((NSRange(location: startGlyph, length: count - startGlyph), top, max(bottom - top, 1), nil, 0))
    }
}

@MainActor
private final class ReaderScrollCell: UICollectionViewCell {
    let canvas = ReaderScrollCanvas()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(canvas)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); canvas.frame = contentView.bounds }
    override func prepareForReuse() { super.prepareForReuse(); canvas.block = nil }
}

@MainActor
private final class ReaderScrollCanvas: UIView {
    private let left = ReaderSelectableTextView(frame: .zero, textContainer: nil)
    private let right = ReaderSelectableTextView(frame: .zero, textContainer: nil)
    var onAddPurification: ((String) -> Void)? {
        didSet { left.onAddPurification = onAddPurification; right.onAddPurification = onAddPurification }
    }
    private var speechConfiguration: ReaderTextView?
    func configureSpeech(_ configuration: ReaderTextView) {
        speechConfiguration = configuration
        updateSpeechControls()
    }
    private func updateSpeechControls() {
        guard let block, let config = speechConfiguration else { return }
        let chapter = block.chapter
        let highlight = chapter.chapter.id == config.chapterIndex ? config.speechRange : nil
        for view in [left, right] {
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
    var hasSelection: Bool { left.hasActiveSelection || right.hasActiveSelection }
    func dismissSelection() {
        left.dismissSelection()
        right.dismissSelection()
    }
    var block: ReaderScrollBlock? {
        didSet {
            guard let block else {
                left.attributedText = nil; right.attributedText = nil
                return
            }
            if oldValue?.chapter !== block.chapter {
                left.attributedText = block.chapter.storage
                right.attributedText = block.chapter.storage
            }
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        for textView in [left, right] {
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
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let block else { return }
        let chapter = block.chapter
        left.frame = CGRect(x: chapter.left, y: 0, width: chapter.container.size.width, height: bounds.height)
        left.textContainer.size = chapter.container.size
        left.layoutManager.ensureLayout(for: left.textContainer)
        left.setContentOffset(CGPoint(x: 0, y: block.top), animated: false)
        right.isHidden = block.secondGlyphRange == nil
        if !right.isHidden {
            right.frame = CGRect(x: chapter.columnWidth + 24 + chapter.left, y: 0, width: chapter.container.size.width, height: bounds.height)
            right.textContainer.size = chapter.container.size
            right.layoutManager.ensureLayout(for: right.textContainer)
            right.setContentOffset(CGPoint(x: 0, y: block.secondTop), animated: false)
        }
        updateSpeechControls()
    }
}

@MainActor
struct ReaderTypography {
    let cell: CGFloat
    let bodyAttributes: [NSAttributedString.Key: Any]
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
        let kern = CGFloat(c.letterSpacing * c.fontSize)
        cell = ("国" as NSString).size(withAttributes: [.font: font]).width + kern
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = CGFloat(c.lineSpacing)
        paragraph.paragraphSpacing = CGFloat(c.paragraphSpacing)
        paragraph.firstLineHeadIndent = CGFloat(c.paragraphIndent.count) * cell
        paragraph.alignment = c.fullJustify ? .justified : .natural
        var body: [NSAttributedString.Key: Any] = [
            .font: font, .kern: kern,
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

extension ReaderTextView {
    var scrollTypographyKey: String {
        "\(fontSize)|\(fontPath)|\(letterSpacing)|\(lineSpacing)|\(paragraphSpacing)|\(paragraphIndent)|\(paddingLeft)|\(paddingRight)|\(paddingTop)|\(paddingBottom)|\(fontWeight)|\(titleMode)|\(titleSize)|\(titleTopSpacing)|\(titleBottomSpacing)|\(underlineMode)|\(fullJustify)|\(foregroundColor.hash)|\(onSpeakParagraph != nil)"
    }
}
