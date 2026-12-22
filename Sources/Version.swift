import Foundation

enum Version {
    /// Versions are tags such as v1.2.0; a build after a tag (v1.2.0-3-gabc123) counts as that tag. A build with no tag is older than any.
    static func isNewer(_ version: String, than current: String) -> Bool {
        func numbers(_ text: String) -> [Int] {
            let parts = (text.hasPrefix("v") ? text.dropFirst() : Substring(text)).split(separator: "-").first?.split(separator: ".").map { Int($0) } ?? []
            return parts.contains(nil) ? [] : parts.compactMap { $0 }
        }
        let new = numbers(version), old = numbers(current)
        guard !new.isEmpty else { return false }
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0, b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }
}
