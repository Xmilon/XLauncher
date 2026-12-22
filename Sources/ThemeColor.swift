import Foundation

/// The user's background color, saved as RRGGBB.
struct ThemeColor: RawRepresentable, Equatable, Hashable {
    let red, green, blue: Double

    init(red: Double, green: Double, blue: Double) {
        // Color pickers can return wide-gamut values outside 0...1.
        (self.red, self.green, self.blue) = (min(1, max(0, red)), min(1, max(0, green)), min(1, max(0, blue)))
    }

    init?(rawValue: String) {
        guard rawValue.count == 6, let value = UInt32(rawValue, radix: 16) else { return nil }
        self.init(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    var rawValue: String {
        [red, green, blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }

    static let presets = ["5B5BD6", "0A84FF", "14B8A6", "22C55E", "F59E0B", "EF4444", "EC4899", "64748B"].compactMap(ThemeColor.init(rawValue:))
    static let standard = presets[0]
}
