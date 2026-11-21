import Foundation

enum ReaderTextRules {
    static let forbiddenStart = "，。、；：？！…—」』）》〉】”’,.;:?!)"
    static let forbiddenEnd = "「『（《〈【“‘("

    static func spacing(after character: Character, before next: Character, previous: Character?,
                        kern: CGFloat, em: CGFloat) -> CGFloat {
        guard !character.isNewline, !next.isNewline else { return 0 }
        if isWesternWordCharacter(character), isWesternWordCharacter(next) { return 0 }
        let leadingOpener = (previous == nil || previous?.isNewline == true) && forbiddenEnd.contains(character)
        if !leadingOpener, isFullWidthPunctuation(character), isFullWidthPunctuation(next) {
            return kern - em / 2
        }
        return kern
    }

    static func displayText(_ text: String) -> String {
        // Repeated standalone periods are scene dividers. Keep their UTF-16 offsets.
        guard text.contains("...") else { return text }
        return text.components(separatedBy: "\n").map { line in
            guard line.count >= 3, line.allSatisfy({ $0 == "." }) else { return line }
            return String(repeating: "·", count: line.count)
        }.joined(separator: "\n")
    }

    static func isFullWidthPunctuation(_ character: Character) -> Bool {
        character.isPunctuation && character.unicodeScalars.contains { $0.value > 0x7F }
    }

    private static func isWesternWordCharacter(_ character: Character) -> Bool {
        (character.isLetter || character.isNumber) && character.unicodeScalars.allSatisfy {
            $0.isASCII || (0xFF10...0xFF5A).contains($0.value)
        }
    }
}
