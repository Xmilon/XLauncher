import Foundation

/// tools/renew writes this file before it installs XLauncher again. iOS does not replace an app while one of its helper
/// processes runs, such as an app playing music, so the open apps close first, saving like on a real Home Screen.
/// Guest/Install.m quits each helper itself, for when XLauncher is suspended and cannot do this.
@MainActor enum InstallSignal {
    static let file = sharedFolder.appending(path: "installing")
    private static var watch: DispatchSourceFileSystemObject?

    static func start() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        let folder = open(sharedFolder.path, O_EVTONLY)
        guard folder >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: .main)
        source.setEventHandler {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            Task {
                PhoneControl.shared.turnOff() // its silent sound counts as playing
                await Switcher.shared.closeAll()
                try? FileManager.default.removeItem(at: file)
            }
        }
        source.setCancelHandler { close(folder) }
        source.resume()
        watch = source
    }
}
