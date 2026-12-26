import Foundation

/// Finds activity whose app, window title and website together contain every word typed.
struct SearchQuery: Equatable {
    let words: [String]

    init(_ text: String = "") {
        words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var isEmpty: Bool { words.isEmpty }

    func matches(_ window: ActivityEvent.Window) -> Bool {
        words.allSatisfy { word in
            [window.title, window.app, window.site].contains {
                $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}
