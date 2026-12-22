import Foundation

struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var text = ""

    var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
    private var lines: [String] {
        text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map(String.init)
    }
    var title: String { lines.first ?? "New note" }
    var preview: String { lines.dropFirst().first ?? "No more text" }
}
