import Foundation
import Vision

// What tools/control's Rust code (src/ios.rs) needs from iOS. The texts are malloc'd; Rust frees them.

/// iOS's pairing service, through the loopback VPN.
@_cdecl("xl_address")
public func address() -> UnsafeMutablePointer<CChar>? {
    strdup("10.7.0.1:\(RemotePairingPortResolver.resolve(fallback: 49152, timeout: 5))")
}

/// Every word on a screenshot: line number, left, top, right, bottom, sureness, word.
@_cdecl("xl_read_text")
public func readText(_ png: UnsafePointer<UInt8>, _ length: Int) -> UnsafeMutablePointer<CChar>? {
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    // XLauncher is in the background here, where iOS does not allow the GPU.
    if let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: .main) }
    do { try VNImageRequestHandler(data: Data(bytes: png, count: length)).perform([request]) } catch { return nil }
    let lines = (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }.compactMap { $0.topCandidates(1).first }
    var table = ""
    for (number, line) in lines.enumerated() {
        for word in line.string.split(separator: " ") {
            guard let box = try? line.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox else { continue }
            // Vision counts from the bottom.
            table += "\(number)\t\(box.minX)\t\(1 - box.maxY)\t\(box.maxX)\t\(1 - box.minY)\t\(line.confidence * 100)\t\(word)\n"
        }
    }
    return strdup(table)
}
