import Foundation

/// Lets XLauncher's debugger talk to this iPhone. Made on a computer, by idevice_pair or tools/phone.
enum PairingFile {
    static func check(_ data: Data) throws {
        let keys = (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) ?? [:]
        if keys["private_key"] is Data, keys["public_key"] is Data, keys["identifier"] is String { return }
        throw InstallError(keys["HostPrivateKey"] != nil
            ? "This is a \"Lockdown\" pairing file. Create one of the type \"Remote pairing\" instead."
            : "This is not a pairing file.")
    }
}
