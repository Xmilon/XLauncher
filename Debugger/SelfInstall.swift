import Foundation
@_implementationOnly import idevice

/// Installs an app folder over XLauncher, through the same loopback connection as JIT.
/// iOS closes XLauncher while it installs, so this is called in XLauncher's own process: nothing has to report back.
extension DDISession {
    func installApp(at folder: URL, progress: (String) -> Void) throws {
        let tunnel = try makeTunnel()
        defer { tunnel.free() }
        var files: OpaquePointer?
        try IdeviceFFI.check("failed to connect to the file service") { afc_client_connect_rsd(tunnel.adapter, tunnel.handshake, &files) }
        defer { afc_client_free(files) }
        let staging = "/PublicStaging/XLauncher.app"
        if let error = afc_remove_path_and_contents(files, staging) { idevice_error_free(error) } // usually not there
        if let error = afc_make_directory(files, "/PublicStaging") { idevice_error_free(error) } // usually there
        try IdeviceFFI.check("failed to make the staging folder") { afc_make_directory(files, staging) }

        let paths = FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []
        for (index, path) in paths.enumerated() {
            let local = folder.appending(path: path)
            let remote = staging + "/" + path
            if (try? local.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try IdeviceFFI.check("failed to make \(path)") { afc_make_directory(files, remote) }
                continue
            }
            let data = try Data(contentsOf: local, options: .mappedIfSafe)
            var file: OpaquePointer?
            try IdeviceFFI.check("failed to open \(path)") { afc_file_open(files, remote, AfcWrOnly, &file) }
            defer { if let error = afc_file_close(file) { idevice_error_free(error) } }
            try data.withUnsafeBytes { bytes in
                try IdeviceFFI.check("failed to copy \(path)") { afc_file_write(file, bytes.bindMemory(to: UInt8.self).baseAddress, data.count) }
            }
            if index % 20 == 0 { progress("Copying: \(index * 100 / max(paths.count, 1))%") }
        }

        var installer: OpaquePointer?
        try IdeviceFFI.check("failed to connect to the installer") { installation_proxy_connect_rsd(tunnel.adapter, tunnel.handshake, &installer) }
        defer { installation_proxy_client_free(installer) }
        let options = plist_new_dict()
        defer { plist_free(options) }
        plist_dict_set_item(options, "PackageType", plist_new_string("Developer"))
        progress("Installing")
        try IdeviceFFI.check("iOS did not install it") { installation_proxy_install(installer, staging, options) }
    }
}

/// Called with dlsym from XLauncher. Returns nil when done, or the error, which the caller frees.
@_cdecl("XLInstallApp")
public func installApp(_ folder: UnsafePointer<CChar>, _ pairing: UnsafePointer<CChar>, _ progress: @convention(c) (UnsafePointer<CChar>) -> Void) -> UnsafeMutablePointer<CChar>? {
    do {
        let session = DDISession(pairingFilePath: String(cString: pairing), configuration: StikJIT.Configuration().resolved())
        try session.installApp(at: URL(filePath: String(cString: folder))) { text in text.withCString(progress) }
        return nil
    } catch {
        return strdup(error.localizedDescription)
    }
}
