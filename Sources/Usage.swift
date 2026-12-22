import Foundation

/// The arithmetic behind the monitor, apart from iOS so check/ can test it.
enum Usage {
    /// How busy a processor core was between two readings of its counters, 0 to 1. The counters are 32-bit and start over.
    static func busy(from old: [UInt32], to new: [UInt32], idle: Int) -> Double {
        guard old.count == new.count, new.indices.contains(idle) else { return 0 }
        let passed = zip(new, old).map { Double($0 &- $1) }
        let total = passed.reduce(0, +)
        return total > 0 ? 1 - passed[idle] / total : 0
    }

    /// Bytes per second between two readings of 32-bit counters, by network interface. One that just appeared does not count.
    static func rate(from old: [String: UInt32], to new: [String: UInt32], seconds: Double) -> Double {
        guard seconds > 0 else { return 0 }
        return new.reduce(0) { sum, entry in sum + (old[entry.key].map { Double(entry.value &- $0) } ?? 0) } / seconds
    }
}
