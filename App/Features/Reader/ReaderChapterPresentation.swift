import Foundation
#if SWIFT_PACKAGE
import LegadoCore
#endif

final class ReaderChapterPresentation {
    private struct Key: Hashable {
        let chapter: String
        let mode: Int
    }
    private var chapters: [Key: (original: String, displayed: String)] = [:]
    private var letters: [Int: [Unicode.Scalar: String]] = [:]

    static func preservingLength(_ original: String, _ converted: String?) -> String {
        guard let converted, converted.utf16.count == original.utf16.count else { return original }
        return converted
    }

    func convert(_ original: String, mode: Int, chapter: String? = nil) -> String {
        guard mode == 1 || mode == 2, !original.isEmpty else { return original }
        let key = chapter.map { Key(chapter: $0, mode: mode) }
        if let key, let cached = chapters[key], cached.original.utf8.elementsEqual(original.utf8) { return cached.displayed }
        let transform = StringTransform(mode == 1 ? "Hant-Hans" : "Hans-Hant")
        var output = ""
        output.reserveCapacity(original.utf8.count)
        for character in original {
            let scalar = character.unicodeScalars.count == 1 ? character.unicodeScalars.first : nil
            if let scalar, let mapped = letters[mode]?[scalar] {
                output += mapped
            } else {
                let text = String(character)
                let mapped = Self.preservingLength(text, text.applyingTransform(transform, reverse: false))
                if let scalar { letters[mode, default: [:]][scalar] = mapped }
                output += mapped
            }
        }
        if let key {
            if chapters.count >= 16 { chapters.removeAll(keepingCapacity: true) }
            chapters[key] = (original, output)
        }
        return output
    }
}

extension ReaderViewModel {
    func displayed(_ text: String, index: Int? = nil) -> String {
        presentation.convert(text, mode: conversion, chapter: index.flatMap { chapters.indices.contains($0) ? chapters[$0].id : nil })
    }

    var content: String { displayed(rawContent, index: currentIndex) }
    var title: String { currentChapter == nil ? rawTitle : displayed(rawTitle) }
    var previousContent: String { displayed(rawPreviousContent, index: previousLoadedIndex) }
    var previousTitle: String { displayed(rawPreviousTitle) }
    var continuationContent: String { displayed(rawContinuationContent, index: continuationLoadedIndex) }
    var continuationTitle: String { displayed(rawContinuationTitle) }
    var scrollChapters: [ReaderScrollChapter] {
        guard conversion != 0 else { return rawScrollChapters }
        return rawScrollChapters.map {
            .init(id: $0.id, title: displayed($0.title), content: displayed($0.content, index: $0.id), error: $0.error)
        }
    }
}

struct ChapterVolumes {
    struct Volume {
        var heading: BookChapter?
        var chapters: [BookChapter] = []
    }

    let groups: [Volume]

    init(_ chapters: [BookChapter]) {
        var groups = [Volume()]
        for chapter in chapters {
            if chapter.isVolume { groups.append(Volume(heading: chapter)) }
            else { groups[groups.count - 1].chapters.append(chapter) }
        }
        self.groups = groups
    }

    func heading(for chapter: BookChapter?) -> String? {
        groups.first { $0.chapters.contains { $0.id == chapter?.id } }?.heading?.id
    }

    func rows(descending: Bool, collapsed: Set<String>, ignoresCollapse: Bool) -> [BookChapter] {
        let ordered = descending ? Array(groups.reversed()) : groups
        return ordered.flatMap { group -> [BookChapter] in
            let header = group.heading.map { [$0] } ?? []
            if !ignoresCollapse, let id = group.heading?.id, collapsed.contains(id) { return header }
            return header + (descending ? Array(group.chapters.reversed()) : group.chapters)
        }
    }
}
