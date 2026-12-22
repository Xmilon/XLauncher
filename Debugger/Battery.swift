import Foundation
@_implementationOnly import idevice

/// Battery facts that iOS gives a computer but not an app, asked over the same connection as JIT.
extension DDISession {
    static let batteryKeys = ["SystemLoad", "AppleRawMaxCapacity", "DesignCapacity", "CycleCount", "CurrentCapacity"]

    /// JSON with the numbers above that this iPhone has. Temperatures are not worth asking for: iOS 27 answers 0.
    func battery() throws -> String {
        let tunnel = try makeTunnel()
        defer { tunnel.free() }
        var client: OpaquePointer?
        try IdeviceFFI.check("failed to connect to the diagnostics service") { diagnostics_relay_client_connect_rsd(tunnel.adapter, tunnel.handshake, &client) }
        defer { diagnostics_relay_client_free(client) }
        var result: plist_t?
        try IdeviceFFI.check("failed to read the battery") { diagnostics_relay_client_ioregistry(client, nil, "AppleSmartBattery", nil, &result) }
        defer { if let result { plist_free(result) } }
        var bytes: UnsafeMutablePointer<CChar>?
        var length: UInt32 = 0
        guard let result, plist_to_bin(result, &bytes, &length) == PLIST_ERR_SUCCESS, let bytes else { throw StikJITError.device(code: -1, subCode: 0, message: "No battery data") }
        defer { plist_mem_free(bytes) }
        let data = try PropertyListSerialization.propertyList(from: Data(bytes: bytes, count: Int(length)), format: nil)
        var facts: [String: Int] = [:]
        for key in Self.batteryKeys { facts[key] = Self.number(key, in: data) }
        return String(decoding: try JSONSerialization.data(withJSONObject: facts), as: UTF8.self)
    }

    /// The facts sit in different dictionaries inside each other, depending on the model.
    private static func number(_ key: String, in value: Any) -> Int? {
        guard let dictionary = value as? [String: Any] else { return nil }
        if let number = dictionary[key] as? NSNumber { return number.intValue }
        for inner in dictionary.keys.sorted() { if let found = number(key, in: dictionary[inner]!) { return found } }
        return nil
    }
}
