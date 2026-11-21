import SwiftUI
import UIKit

struct ReaderTextView: UIViewRepresentable {
    let text: String
    let title: String
    let previousTitle: String?
    let previousText: String
    let isPreviousReady: Bool
    let continuationTitle: String?
    let continuationText: String
    let isContinuationReady: Bool
    let isVolume: Bool
    let fontSize: Double
    let fontPath: String
    let letterSpacing: Double
    let lineSpacing: Double
    let paragraphSpacing: Double
    let paragraphIndent: String
    let paddingLeft: Double
    let paddingRight: Double
    let paddingTop: Double
    let paddingBottom: Double
    let headerInset: Double
    let footerInset: Double
    let fontWeight: Int
    let titleMode: Int
    let titleSize: Double
    let titleTopSpacing: Double
    let titleBottomSpacing: Double
    let underlineMode: Int
    let isSelectable: Bool
    let fullJustify: Bool
    let pageAnimation: Int
    let isEInkMode: Bool
    let clickActions: [Int]
    let backgroundColor: UIColor
    let foregroundColor: UIColor
    let requestedPosition: Int
    let jumpPosition: Int?
    var typographyAnchor: Int?
    let renderRevision: Int
    var chapterRevision = 0
    var chapterIndex = 0
    var usesTwoPages = false
    var spreadStartPosition = 0
    var previousSpreadChapter: Int?
    var pageBackgroundColor: UIColor?
    var pageBackgroundImage: UIImage?
    var pageBackgroundFrame = CGRect.zero
    @Binding var readerPosition: Int
    @Binding var pageRanges: [NSRange]
    @Binding var currentPage: Int
    @Binding var totalPages: Int
    let isAutoReading: Bool
    let isAutoReadPaused: Bool
    let isLoadingNextChapter: Bool
    let secondsPerScreen: Double
    let onReachedEnd: (Int) -> Void
    let onReachedStart: (Int, Int?) -> Void
    let onEnteredPrevious: (Int) -> Void
    let onEnteredContinuation: (Int) -> Bool
    let onDeferredRender: () -> Void
    let onCancelNextLoading: () -> Void
    let onPageChanged: () -> Void
    let onTapAction: (Int) -> Void
    var onAddPurification: ((String) -> Void)? = nil
    var onManualNavigation: (() -> Void)? = nil
    var speechFollowPosition: Int? = nil
    var speechRange: NSRange? = nil
    var speechIsPaused = false
    var onSpeakParagraph: ((Int, Int) -> Void)? = nil
    var followingChapterIndex: Int? = nil
    var tapX1 = 1.0 / 3
    var tapX2 = 2.0 / 3
    var tapY1 = 1.0 / 3
    var tapY2 = 2.0 / 3
    var scrollsToTop = false
    var inputActions: ReaderInputActions? = nil
    var adjacentPagedChapters: [ReaderScrollChapter] = []

    private func preparedPageImage(_ text: NSAttributedString, pages: [ReaderTextPage], atEnd: Bool,
                                   matching live: ReaderLayoutTextView, previewView: ReaderLayoutTextView? = nil) -> UIImage? {
        guard let page = atEnd ? pages.last : pages.first else { return nil }
        let geometry = live.pageGeometry
        let storage = NSTextStorage(attributedString: text)
        let manager: NSLayoutManager
        if let previewView {
            manager = previewView.layoutManager
        } else {
            manager = NSLayoutManager()
            let container = ReaderLineContainer(size: CGSize(width: geometry.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = geometry.padding
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
        }
        let bounds = live.convert(live.bounds, to: nil)
        let backgroundFrame = pageBackgroundFrame.isEmpty ? .zero
            : pageBackgroundFrame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let inset = live.textContainerInset
        let origin = CGPoint(x: inset.left, y: inset.top - page.offset)
        return withExtendedLifetime(storage) {
            ReaderPageRenderer.render(size: bounds.size, scale: geometry.scale,
                                      color: pageBackgroundColor ?? backgroundColor,
                                      image: pageBackgroundImage, imageFrame: backgroundFrame) { context in
                context.saveGState()
                context.clip(to: CGRect(x: 0, y: inset.top, width: bounds.width, height: page.visibleHeight))
                manager.drawBackground(forGlyphRange: page.glyphRange, at: origin)
                manager.drawGlyphs(forGlyphRange: page.glyphRange, at: origin)
                context.restoreGState()
            }.image
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        // Pagination uses NSLayoutManager. Start in TextKit 1 rather than
        // switching a TextKit 2 view after its content size has been computed.
        let view = ReaderLayoutTextView()
        inputActions?.turnPage = { [weak coordinator = context.coordinator] direction in
            guard let coordinator else { return false }
            coordinator.turnPage(direction)
            return true
        }
        view.onLayout = { [weak coordinator = context.coordinator] view in
            guard let coordinator else { return }
            let previousSize = coordinator.lastViewportSize
            coordinator.lastViewportSize = view.bounds.size
            if previousSize != .zero, previousSize != view.bounds.size { coordinator.cancelTransitions() }
            if coordinator.hasPendingScroll {
                coordinator.applyPendingScroll(in: view)
                return
            }
            if previousSize != .zero, previousSize != view.bounds.size {
                coordinator.scroll(to: coordinator.parent.readerPosition, in: view)
            } else {
                coordinator.reportPage(in: view)
                coordinator.reportPageRanges(in: view)
            }
        }
        view.accessibilityIdentifier = "reader.text"
        let effectivePageAnimation = isEInkMode ? 4 : pageAnimation
        view.paginates = effectivePageAnimation != 3
        view.usesTwoPages = usesTwoPages && view.paginates
        view.backgroundColor = backgroundColor
        view.isOpaque = backgroundColor != .clear
        view.delegate = context.coordinator
        view.contentInsetAdjustmentBehavior = .never
        view.isEditable = false
        view.scrollsToTop = scrollsToTop
        view.isSelectable = isSelectable
        (view as? ReaderSelectableTextView)?.onAddPurification = onAddPurification
        view.alwaysBounceVertical = effectivePageAnimation == 3
        view.isScrollEnabled = true
        view.panGestureRecognizer.isEnabled = effectivePageAnimation == 3
        view.textContainer.lineFragmentPadding = 4
        view.showsVerticalScrollIndicator = false
        view.isPagingEnabled = false
        view.decelerationRate = effectivePageAnimation == 3 ? .normal : .fast
        context.coordinator.installDisplayLink(for: view)
        context.coordinator.installGestures(on: view)
        context.coordinator.updateInteractionMode(on: view, isScrollMode: effectivePageAnimation == 3)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let viewportSizeChanged = view.bounds.size != .zero
            && context.coordinator.lastViewportSize != view.bounds.size
        if viewportSizeChanged {
            context.coordinator.cancelTransitions()
            context.coordinator.lastViewportSize = view.bounds.size
        }
        let effectivePageAnimation = isEInkMode ? 4 : pageAnimation
        if context.coordinator.renderedPageAnimation != effectivePageAnimation {
            context.coordinator.cancelTransitions()
            context.coordinator.renderedPageAnimation = effectivePageAnimation
        }
        if let layoutView = view as? ReaderLayoutTextView {
            layoutView.paginates = effectivePageAnimation != 3
            layoutView.usesTwoPages = usesTwoPages && layoutView.paginates
        }
        if viewportSizeChanged {
            view.layoutManager.invalidateLayout(
                forCharacterRange: NSRange(location: 0, length: view.textStorage.length),
                actualCharacterRange: nil
            )
        }
        view.scrollsToTop = scrollsToTop
        view.isSelectable = isSelectable
        (view as? ReaderSelectableTextView)?.onAddPurification = onAddPurification
        view.alwaysBounceVertical = effectivePageAnimation == 3
        view.isScrollEnabled = true
        view.panGestureRecognizer.isEnabled = effectivePageAnimation == 3
        view.showsVerticalScrollIndicator = false
        view.isPagingEnabled = false
        view.decelerationRate = effectivePageAnimation == 3 ? .normal : .fast
        context.coordinator.updateInteractionMode(on: view, isScrollMode: effectivePageAnimation == 3)
        view.backgroundColor = backgroundColor
        view.isOpaque = backgroundColor != .clear
        view.scrollsToTop = scrollsToTop
        view.isSelectable = isSelectable
        (view as? ReaderSelectableTextView)?.onAddPurification = onAddPurification
        let contentKey = text.hashValue
        let primaryContentKey = "\(chapterRevision)|\(title)|\(text)".hashValue
        let showsContinuation = effectivePageAnimation == 3 && isContinuationReady && continuationTitle != nil
        let showsFacingContinuation = usesTwoPages && isContinuationReady && continuationTitle != nil && !continuationText.isEmpty
        let showsPrevious = showsContinuation && isPreviousReady && previousTitle != nil
        let adjacentContentKey = showsPrevious || showsContinuation || showsFacingContinuation
            ? "\(showsPrevious)|\(previousTitle ?? "")|\(previousText)|\(showsContinuation)|\(continuationTitle ?? "")|\(continuationText)".hashValue : 0
        let displaysTitle = titleMode != 2 || isVolume
        let titlePrefix = displaysTitle && !title.isEmpty ? title + "\n" : ""
        let typography = ReaderTypography(configuration: self)
        let layoutView = view as? ReaderLayoutTextView
        layoutView?.setBodyGrid(insets: .init(
            top: CGFloat(paddingTop + headerInset), left: CGFloat(paddingLeft),
            bottom: CGFloat(paddingBottom + footerInset), right: CGFloat(paddingRight)
        ), cell: typography.cell)
        let styleKey = "\(chapterRevision)|\(contentKey)|\(usesTwoPages)|\(title)|\(isVolume)|\(fontSize)|\(fontPath)|\(letterSpacing)|\(lineSpacing)|\(paragraphSpacing)|\(paragraphIndent)|\(paddingLeft)|\(paddingRight)|\(paddingTop)|\(paddingBottom)|\(headerInset)|\(footerInset)|\(fontWeight)|\(titleMode)|\(titleSize)|\(titleTopSpacing)|\(titleBottomSpacing)|\(underlineMode)|\(isSelectable)|\(fullJustify)|\(effectivePageAnimation)|\(layoutView?.pageGeometry.width ?? 0)"
        let contentChanged = context.coordinator.styleKey != styleKey || context.coordinator.adjacentContentKey != adjacentContentKey
        let layoutStyle = scrollTypographyKey + "|\(effectivePageAnimation)|\(headerInset)|\(footerInset)|\(usesTwoPages)|\(foregroundColor.hash)|\(pageBackgroundColor?.hash ?? 0)|\(pageBackgroundImage?.hash ?? 0)|\(pageBackgroundFrame)"
        if context.coordinator.preparedStyle != layoutStyle {
            context.coordinator.preparedStyle = layoutStyle
            context.coordinator.preparedChapters.removeAll()
        }
        if !contentChanged {
            layoutView?.spreadStartCharacter = context.coordinator.renderedPrefixLength
                + min(max(spreadStartPosition, 0), text.utf16.count)
        }
        if contentChanged {
            if context.coordinator.shouldDeferRender(in: view) {
                context.coordinator.needsDeferredRender = true
                return
            }
            let primaryContentChanged = context.coordinator.primaryContentKey != primaryContentKey
            context.coordinator.preparedTurnImage = nil
            if primaryContentChanged, effectivePageAnimation != 3,
               let oldIndex = context.coordinator.displayedChapterIndex, oldIndex != chapterIndex {
                context.coordinator.preparePageTurn(chapterIndex > oldIndex ? 1 : -1, in: view)
            } else if context.coordinator.styleKey != styleKey { context.coordinator.cancelTransitions() }
            context.coordinator.displayedChapterIndex = chapterIndex
            let visiblePosition = context.coordinator.contentCharacter(at: view.contentOffset, in: view)
            context.coordinator.resetAutoReadForPageChange()
            context.coordinator.resetPageRangeRetry()
            context.coordinator.contentKey = contentKey
            context.coordinator.primaryContentKey = primaryContentKey
            context.coordinator.adjacentContentKey = adjacentContentKey
            context.coordinator.styleKey = styleKey
            let prepared = context.coordinator.preparedChapters[chapterIndex].flatMap { chapter in
                chapter.title == title && chapter.text == text && chapter.geometry == layoutView?.pageGeometry
                    && !isVolume && !showsPrevious && !showsContinuation ? chapter : nil
            }
            var rendered = NSMutableAttributedString(string: "")
            context.coordinator.previousBodyStart = nil
            context.coordinator.previousBodyEnd = nil
            context.coordinator.continuationSectionStart = nil
            context.coordinator.continuationBodyStart = nil
            if showsPrevious {
                let previousHeading = displaysTitle ? (previousTitle ?? "") + "\n" : ""
                rendered.append(typography.heading(previousHeading))
                context.coordinator.previousBodyStart = rendered.length
                rendered.append(typography.body(previousText.isEmpty ? String(repeating: "\n", count: 80) : previousText))
                context.coordinator.previousBodyEnd = rendered.length
                rendered.append(typography.body("\n\n"))
            }
            context.coordinator.currentSectionStart = rendered.length
            if !titlePrefix.isEmpty {
                rendered.append(typography.heading(titlePrefix))
            }
            context.coordinator.renderedPrefixLength = rendered.length
            if let prepared { rendered = NSMutableAttributedString(attributedString: prepared.textLayout) }
            else { rendered.append(typography.body(text)) }
            context.coordinator.currentBodyEnd = rendered.length
            if showsContinuation {
                rendered.append(typography.body("\n\n"))
                context.coordinator.continuationSectionStart = rendered.length
                let continuationHeading = displaysTitle ? (continuationTitle ?? "") + "\n" : ""
                rendered.append(typography.heading(continuationHeading))
                context.coordinator.continuationBodyStart = rendered.length
                rendered.append(typography.body(continuationText.isEmpty ? String(repeating: "\n", count: 80) : continuationText))
            }
            if let layoutView {
                let geometry = layoutView.pageGeometry
                if let prepared {
                    layoutView.preparedPages = (prepared.geometry, prepared.pages)
                    if primaryContentChanged, speechRange == nil,
                       requestedPosition == (prepared.previewsEnd ? Int.max : 0) {
                        context.coordinator.preparedTurnImage = prepared.preview
                    }
                } else if fullJustify {
                    ReaderTypography.fitLineEndPunctuation(in: rendered, width: geometry.width, padding: geometry.padding)
                }
                layoutView.spreadStartCharacter = context.coordinator.renderedPrefixLength
                    + min(max(spreadStartPosition, 0), text.utf16.count)
                if showsFacingContinuation {
                    let heading = typography.heading(titleMode != 2 ? (continuationTitle ?? "") + "\n" : "")
                    let next = NSMutableAttributedString(attributedString: heading)
                    layoutView.continuationBodyStart = next.length
                    next.append(typography.body(continuationText))
                    if fullJustify { ReaderTypography.fitLineEndPunctuation(in: next, width: geometry.width, padding: geometry.padding) }
                    layoutView.continuationText = next
                } else {
                    layoutView.continuationText = nil
                }
            }
            context.coordinator.isApplyingContent = true
            (view as? ReaderLayoutTextView)?.invalidatePagination()
            view.attributedText = rendered
            context.coordinator.isApplyingContent = false
            context.coordinator.scroll(
                to: primaryContentChanged ? requestedPosition : typographyAnchor ?? visiblePosition,
                in: view
            )
            let generation = context.coordinator.layoutGeneration
            DispatchQueue.main.async { [weak coordinator = context.coordinator] in
                guard coordinator?.layoutGeneration == generation else { return }
                coordinator?.reportPage(in: view)
                coordinator?.reportPageRanges(in: view)
            }
        } else if viewportSizeChanged, !context.coordinator.hasPendingScroll {
            context.coordinator.scroll(to: readerPosition, in: view)
            let generation = context.coordinator.layoutGeneration
            DispatchQueue.main.async { [weak coordinator = context.coordinator] in
                guard coordinator?.layoutGeneration == generation else { return }
                coordinator?.reportPage(in: view)
                coordinator?.reportPageRanges(in: view)
            }
        }
        if let jumpPosition = jumpPosition ?? speechFollowPosition, context.coordinator.lastJumpPosition != jumpPosition {
            context.coordinator.lastJumpPosition = jumpPosition
            context.coordinator.scroll(to: jumpPosition, in: view, interruptsPageTurn: true)
        } else if jumpPosition == nil && speechFollowPosition == nil {
            context.coordinator.lastJumpPosition = nil
        }
        if let selectable = view as? ReaderLayoutTextView {
            let prefix = context.coordinator.renderedPrefixLength
            selectable.speechBodyStart = prefix
            selectable.speechBodyLength = text.utf16.count
            selectable.speechBodyHighlight = speechRange
            selectable.speechIsPaused = speechIsPaused
            selectable.speechBackgroundIsDark = (pageBackgroundColor ?? backgroundColor).readerLuminance < 0.5
            selectable.speechChapter = chapterIndex
            selectable.speechFollowingChapter = followingChapterIndex
            selectable.onSpeakParagraph = onSpeakParagraph
            selectable.updateSpeechControls()
            selectable.updatePageDrawingColor(foregroundColor, force: contentChanged)
            if totalPages > 0, selectable.paginates {
                let geometry = selectable.pageGeometry
                let chapters = adjacentPagedChapters.filter {
                    $0.id > chapterIndex ? currentPage >= max(1, totalPages - 2) : currentPage <= 3
                }
                let coordinator = context.coordinator
                let retained = Set(adjacentPagedChapters.map(\.id)).union([chapterIndex])
                coordinator.preparedChapters = coordinator.preparedChapters.filter { retained.contains($0.key) }
                if geometry.width > 0 {
                    for chapter in chapters where !chapter.content.isEmpty {
                        let previewsEnd = chapter.id < chapterIndex
                        if let prepared = coordinator.preparedChapters[chapter.id],
                           (!previewsEnd || prepared.previewsEnd),
                           prepared.geometry == geometry, prepared.title == chapter.title, prepared.text == chapter.content { continue }
                        let text = NSMutableAttributedString(attributedString: typography.heading(
                            titleMode != 2 && !chapter.title.isEmpty ? chapter.title + "\n" : ""
                        ))
                        text.append(typography.body(chapter.content))
                        if fullJustify { ReaderTypography.fitLineEndPunctuation(in: text, width: geometry.width, padding: geometry.padding) }
                        var previewView: ReaderLayoutTextView?
                        if previewsEnd, !usesTwoPages, (0...2).contains(effectivePageAnimation) {
                            // UITextView configures TextKit differently from a standalone layout manager.
                            let offline = ReaderLayoutTextView()
                            offline.frame = CGRect(origin: .zero, size: selectable.bounds.size)
                            offline.isEditable = false
                            offline.isSelectable = selectable.isSelectable
                            offline.paginates = true
                            offline.textContainerInset = selectable.textContainerInset
                            offline.textContainer.lineFragmentPadding = geometry.padding
                            offline.textContainer.size.width = geometry.width
                            offline.attributedText = text
                            offline.updatePagination()
                            previewView = offline
                        }
                        let pages = previewView?.pages ?? geometry.paginate(text)
                        let preview = usesTwoPages || !(0...2).contains(effectivePageAnimation) ? nil :
                            preparedPageImage(text, pages: pages, atEnd: previewsEnd, matching: selectable, previewView: previewView)
                        coordinator.preparedChapters[chapter.id] = (chapter.title, chapter.content, geometry, text, pages, preview, previewsEnd)
                    }
                }
            }
        }
        if isLoadingNextChapter { context.coordinator.cancelTransitions() }
        context.coordinator.updateAutoRead(
            isRunning: isAutoReading,
            isPaused: isAutoReadPaused,
            secondsPerScreen: secondsPerScreen
        )
        // SwiftUI can reset the bindings after the chapter's TextKit layout has
        // already completed. Reconcile them even when the text/style is unchanged.
        if view.bounds.width > 0, view.bounds.height > 0 {
            context.coordinator.reportPage(in: view)
            if pageRanges.isEmpty { context.coordinator.reportPageRanges(in: view) }
        }
    }

    static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
        coordinator.invalidate()
    }


}


enum ReaderTapZones {
    static func index(x: CGFloat, y: CGFloat, size: CGSize, x1: Double, x2: Double, y1: Double, y2: Double) -> Int {
        let x = Double(x / max(size.width, 1)), y = Double(y / max(size.height, 1))
        let column = x < x1 ? 0 : (x < x2 ? 1 : 2)
        let row = y < y1 ? 0 : (y < y2 ? 1 : 2)
        return row * 3 + column
    }
}

extension ReaderTextView.Coordinator {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === readerTap || otherGestureRecognizer === readerTap
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        (textView as? ReaderSelectableTextView)?.selectionMenu(for: range)
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, willPresentEditMenuWith animator: any UIEditMenuInteractionAnimating) {
        (textView as? ReaderSelectableTextView)?.isSelectionMenuVisible = true
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, willDismissEditMenuWith animator: any UIEditMenuInteractionAnimating) {
        (textView as? ReaderSelectableTextView)?.isSelectionMenuVisible = false
    }

}
