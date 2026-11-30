import Foundation

/// Text searched in the transcriptions, with how it must match.
public struct SearchQuery: Equatable, Sendable {
    /// Text of the search field, as typed.
    public var text: String
    /// Whether the case must match; otherwise "paris" also finds "Paris".
    public var matchesCase: Bool
    /// Whether a match must be a whole word: no letter, digit or underscore glued to its edges.
    public var matchesWholeWord: Bool

    public init(_ text: String = "", matchesCase: Bool = false, matchesWholeWord: Bool = false) {
        self.text = text
        self.matchesCase = matchesCase
        self.matchesWholeWord = matchesWholeWord
    }

    /// Whether the text is blank: it then filters and marks nothing.
    public var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether `string` contains a match; always true when the query is blank.
    public func isFound(in string: String) -> Bool {
        isBlank || firstMatch(in: string, from: string.startIndex) != nil
    }

    /// Every match in `string`, in order and without overlap; none when the query is blank.
    public func matches(in string: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var from = string.startIndex
        while let match = firstMatch(in: string, from: from) {
            found.append(match)
            from = match.upperBound
        }
        return found
    }

    private func firstMatch(in string: String, from start: String.Index) -> Range<String.Index>? {
        guard !isBlank else { return nil }
        let options: String.CompareOptions = matchesCase ? [] : .caseInsensitive
        var from = start
        while from < string.endIndex, let match = string.range(of: text, options: options, range: from..<string.endIndex) {
            if !matchesWholeWord || Self.isWhole(match, in: string) { return match }
            from = string.index(after: match.lowerBound)
        }
        return nil
    }

    /// Whether neither edge of `match` cuts through a word: a word character at an edge of the match must not
    /// have another one right beyond it.
    private static func isWhole(_ match: Range<String.Index>, in string: String) -> Bool {
        let first = string[match.lowerBound]
        let last = string[string.index(before: match.upperBound)]
        if isWordCharacter(first), match.lowerBound > string.startIndex,
            isWordCharacter(string[string.index(before: match.lowerBound)])
        {
            return false
        }
        if isWordCharacter(last), match.upperBound < string.endIndex, isWordCharacter(string[match.upperBound]) {
            return false
        }
        return true
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}
