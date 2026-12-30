import Foundation

/// Text prepared for looking for several things in it, ignoring case and accents.
struct FoldedText {
    let text: String
    /// Lower-case ASCII with accents removed and punctuation such as dashes replaced by `other`.
    /// Nil if the text has anything trickier in it, which is left to Foundation.
    fileprivate let bytes: [UInt8]?

    private static let other: UInt8 = 0xFF

    init(_ text: String) {
        self.text = text
        bytes = text.utf8.withContiguousStorageIfAvailable(Self.fold) ?? nil
    }

    private static func fold(_ utf8: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
        var result: [UInt8] = []
        result.reserveCapacity(utf8.count)
        var i = 0
        while i < utf8.count {
            let b = utf8[i]
            switch b {
            case 0..<0x80:
                result.append(b >= 0x41 && b <= 0x5A ? b | 0x20 : b)
                i += 1
            case 0xC2 where utf8[i + 1] == 0xB7: // Middle dot.
                result.append(other)
                i += 2
            case 0xC3...0xC5:
                let letter = letters[(Int(b) & 0x1F) << 6 + Int(utf8[i + 1]) & 0x3F - firstLetter]
                guard letter != 0 else { return nil }
                result.append(letter)
                i += 2
            case 0xE2:
                // Dashes, quotes, bullets and ellipses; then shapes, dingbats and Braille patterns.
                let second = utf8[i + 1], third = utf8[i + 2]
                guard second == 0x80 && (0x90...0xA7).contains(third) || (0x94...0x9E).contains(second) || (0xA0...0xA3).contains(second) else { return nil }
                result.append(other)
                i += 3
            default:
                return nil
            }
        }
        return result
    }

    private static let firstLetter = 0xC0
    /// The plain letter for each accented one from À to ſ; 0 for those that aren't just a letter with an accent.
    private static let letters: [UInt8] = (firstLetter...0x17F).map { code in
        let parts = Array(String(Character(Unicode.Scalar(UInt32(code))!)).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard parts.count > 1, parts[0].isASCII else { return 0 }
        return UInt8(parts[0].value) | 0x20
    }
}

/// Looks for a piece of text, ignoring case and accents.
struct TextMatcher {
    private let text: String
    /// In lower case; nil unless it's all ASCII.
    private let ascii: [UInt8]?

    init(_ text: String) {
        self.text = text
        ascii = !text.isEmpty && text.utf8.allSatisfy { $0 < 0x80 } ? FoldedText(text).bytes : nil
    }

    func matches(_ other: FoldedText) -> Bool {
        // Comparing bytes is many times faster than going through Foundation, and most titles allow it.
        if let ascii, let bytes = other.bytes { return Self.contains(ascii, in: bytes) }
        return other.text.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private static func contains(_ needle: [UInt8], in bytes: [UInt8]) -> Bool {
        guard bytes.count >= needle.count else { return false }
        return needle.withUnsafeBufferPointer { needle in
            bytes.withUnsafeBufferPointer { bytes in
                for start in 0...(bytes.count - needle.count) where bytes[start] == needle[0] {
                    var i = 1
                    while i < needle.count, bytes[start + i] == needle[i] { i += 1 }
                    if i == needle.count { return true }
                }
                return false
            }
        }
    }
}

/// Finds activity whose app, window title and website together contain every word typed.
struct SearchQuery: Equatable {
    let words: [String]
    private let matchers: [TextMatcher]

    init(_ text: String = "") {
        words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        matchers = words.map(TextMatcher.init)
    }

    var isEmpty: Bool { words.isEmpty }

    func matches(app: FoldedText, title: FoldedText, site: FoldedText) -> Bool {
        matchers.allSatisfy { $0.matches(title) || $0.matches(app) || $0.matches(site) }
    }

    static func == (a: SearchQuery, b: SearchQuery) -> Bool { a.words == b.words }
}
