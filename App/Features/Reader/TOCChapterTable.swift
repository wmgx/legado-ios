import SwiftUI
import UIKit

// UIKit can jump by row index without instantiating the SwiftUI views above the target.
struct TOCChapterTable<Row: View>: UIViewRepresentable {
    let position: ReaderView.TOCPosition
    let target: Int?
    let interactive: Bool
    let read: Set<String>
    let cached: Set<String>
    let allDownloaded: Bool
    let onPositioned: () -> Void
    @ViewBuilder let row: (BookChapter) -> Row

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ChapterTable {
        let table = ChapterTable(frame: .zero, style: .plain)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.register(ChapterCell.self, forCellReuseIdentifier: "chapter")
        table.separatorStyle = .none
        table.backgroundColor = .clear
        table.estimatedRowHeight = 54
        table.rowHeight = UITableView.automaticDimension
        table.contentInsetAdjustmentBehavior = .never
        table.keyboardDismissMode = .interactive
        table.allowsSelection = false
        return table
    }

    func updateUIView(_ table: ChapterTable, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        table.isUserInteractionEnabled = interactive
        table.accessibilityElementsHidden = !interactive
        if coordinator.positioned != position {
            let old = coordinator.positioned
            coordinator.positioned = position
            let folding = old?.collapsed != position.collapsed && old?.locateRevision == position.locateRevision
                && old?.search == position.search && old?.filter == position.filter && old?.descending == position.descending
            if folding {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.2
                table.layer.add(transition, forKey: "volume")
                table.reloadData()
                DispatchQueue.main.async { onPositioned() }
                return
            }
            let initialWidth = table.bounds.width
            if old?.chapters != position.chapters || old?.currentID != position.currentID || old?.conversion != position.conversion { table.reloadData() }
            table.afterLayout = { [weak table, weak coordinator] in
                guard let table, let coordinator, coordinator.positioned == position else { return }
                guard let target else {
                    table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
                    table.layoutIfNeeded()
                    onPositioned()
                    return
                }
                // The first reload may have happened before SwiftUI proposed the table width.
                if table.bounds.width != initialWidth {
                    table.reloadData()
                    table.layoutIfNeeded()
                }
                table.scrollToRow(at: IndexPath(row: target, section: 0), at: .middle, animated: false)
                table.layoutIfNeeded()
                onPositioned()
            }
            table.setNeedsLayout()
        } else if previous.read != read || previous.cached != cached {
            for cell in table.visibleCells {
                if let index = table.indexPath(for: cell), let chapterCell = cell as? ChapterCell {
                    coordinator.configure(chapterCell, at: index)
                }
            }
        }
    }

    @MainActor final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var parent: TOCChapterTable
        var positioned: ReaderView.TOCPosition?
        private struct HeightKey: Hashable {
            let title: String
            let width: CGFloat
            let size: UIContentSizeCategory
            let bold: Bool
            let volume: Bool
            let downloaded: Bool
        }
        private var heights: [HeightKey: CGFloat] = [:]

        init(parent: TOCChapterTable) { self.parent = parent }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { parent.position.chapters.count }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "chapter", for: indexPath) as? ChapterCell else {
                preconditionFailure("Missing chapter cell registration")
            }
            configure(cell, at: indexPath)
            return cell
        }

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            let chapter = parent.position.chapters[indexPath.row]
            guard tableView.bounds.width > 32 else { return chapter.isVolume ? 44 : 54 }
            let highlighted = chapter.id == parent.position.currentID
            let width = max(1, tableView.bounds.width - 32 - (chapter.isVip && !chapter.isVolume ? 22 : 0))
            let key = HeightKey(title: chapter.title, width: width, size: tableView.traitCollection.preferredContentSizeCategory,
                                bold: highlighted || chapter.isVolume, volume: chapter.isVolume,
                                downloaded: parent.allDownloaded || parent.cached.contains(chapter.url))
            if let height = heights[key] { return height }
            let preferred = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: tableView.traitCollection)
            let title = UIFont.systemFont(ofSize: preferred.pointSize, weight: key.bold ? .semibold : .regular)
            let attributes = [NSAttributedString.Key.font: title]
            let label = chapter.title as NSString
            let lineHeight = ceil(title.lineHeight)
            if chapter.isVolume {
                let countWidth = ("9999 章" as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)]).width
                let size = label.boundingRect(with: CGSize(width: max(1, width - countWidth - 28), height: .greatestFiniteMagnitude),
                                              options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
                let height = max(44, ceil(size.height))
                heights[key] = height
                return height
            }
            let wraps = label.size(withAttributes: attributes).width > width || chapter.title.contains("\n")
            let font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: tableView.traitCollection)
            let statusHeight = parent.allDownloaded || parent.cached.contains(chapter.url)
                ? max(ceil(font.lineHeight), ceil(UIFont.systemFont(ofSize: 12).lineHeight))
                : ceil(font.lineHeight)
            // Match BookChapterStatusRow's spacing, minimum content height and vertical padding.
            let height = max(38, lineHeight * (wraps ? 2 : 1) + 6 + statusHeight) + 16
            heights[key] = height
            return height
        }

        func configure(_ cell: ChapterCell, at index: IndexPath) {
            let chapter = parent.position.chapters[index.row]
            let highlight = chapter.id == parent.position.currentID ? ReadingTheme.accent.opacity(0.08) : .clear
            let content = parent.row(chapter)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(highlight)
            cell.backgroundColor = .clear
            if #available(iOS 16, *) {
                cell.contentConfiguration = UIHostingConfiguration { content }
                    .margins(.all, 0)
                    .minSize(width: 0, height: 44)
            } else {
                cell.host(content)
            }
        }
    }

    final class ChapterTable: UITableView {
        var afterLayout: (() -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.height > 0, let afterLayout else { return }
            self.afterLayout = nil
            DispatchQueue.main.async(execute: afterLayout)
        }
    }

    final class ChapterCell: UITableViewCell {
        private var hosted: UIHostingController<AnyView>?

        func host(_ content: some View) {
            if let hosted {
                hosted.rootView = AnyView(content)
                hosted.view.invalidateIntrinsicContentSize()
                return
            }
            let hosted = UIHostingController(rootView: AnyView(content))
            hosted.view.backgroundColor = .clear
            hosted.view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(hosted.view)
            NSLayoutConstraint.activate([
                hosted.view.topAnchor.constraint(equalTo: contentView.topAnchor),
                hosted.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                hosted.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hosted.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
            ])
            self.hosted = hosted
        }
    }
}
