import Foundation
import Network

/// iOS installs a configuration profile only from a web page, so serve it to this iPhone alone.
@MainActor final class ProfileServer {
    private var listener: NWListener?

    func serve(_ profile: Data) async throws -> URL {
        stop()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/x-apple-aspen-config\r\nContent-Length: \(profile.count)\r\nConnection: close\r\n\r\n"
        let response = Data(head.utf8) + profile
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    listener.cancel()
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .main)
        }
        return URL(string: "http://127.0.0.1:\(port)/")!
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
