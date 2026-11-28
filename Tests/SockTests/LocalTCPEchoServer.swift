import Foundation
import Network
import Testing

final class LocalTCPEchoServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue: DispatchQueue
    private var activeConnections: [NWConnection] = []
    
    let port: UInt16

    init() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        
        let listener = try NWListener(using: params)
        let queue = DispatchQueue(label: "com.intelryzen.socktests.echoserver")

        self.listener = listener
        self.queue = queue

        self.port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let assignedPort = listener.port?.rawValue {
                        continuation.resume(returning: assignedPort)
                    }
                case .failed(let error):
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }

            listener.newConnectionHandler = { _ in }
            listener.start(queue: queue)
        }
        
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        activeConnections.append(connection)
        connection.start(queue: queue)
        receiveAndEcho(on: connection)
    }

    private func receiveAndEcho(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data = data, !data.isEmpty {
                // Echo exact bytes back to the client
                connection.send(content: data, completion: .idempotent)
            }
            if !isComplete && error == nil {
                self?.receiveAndEcho(on: connection)
            }
        }
    }

    func stop() {
        activeConnections.forEach { $0.cancel() }
        listener.cancel()
    }
}