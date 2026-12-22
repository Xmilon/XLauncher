import Foundation
import Network

/// Hands data from XLauncher to its widget over a connection inside this iPhone. Both usual ways, an app group
/// and a shared keychain, are not available to apps signed with xtool and a free account.
/// build.sh puts the same random widgetSecret in both, so other apps get no answer.
enum WidgetChannel {
    private static let port = NWEndpoint.Port(rawValue: 49631)!
    private static var parameters: NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    /// Answers the widget for as long as the result is kept.
    static func serve(_ data: Data) -> NWListener? {
        guard let listener = try? NWListener(using: parameters, on: port) else { return nil }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            let secret = Data(widgetSecret.utf8)
            connection.receive(minimumIncompleteLength: secret.count, maximumLength: secret.count) { received, _, _, _ in
                guard received == secret else { connection.cancel(); return }
                connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
        return listener
    }

    /// Nil when XLauncher is not running.
    static func fetch() async -> Data? {
        let connection = NWConnection(host: "127.0.0.1", port: port, using: parameters)
        defer { connection.cancel() }
        connection.start(queue: .global())
        let timeout = Task { try await Task.sleep(for: .seconds(3)); connection.cancel() }
        defer { timeout.cancel() }
        connection.send(content: Data(widgetSecret.utf8), completion: .idempotent)
        var result = Data()
        while true {
            let (part, done): (Data?, Bool) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { part, _, complete, error in
                    continuation.resume(returning: (part, complete || error != nil))
                }
            }
            if let part { result += part }
            if done || part == nil { return result.isEmpty ? nil : result }
        }
    }
}
