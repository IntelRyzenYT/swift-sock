import Foundation
import Network

public struct NetworkIPTransport: RawIPTransport, Sendable {

    public enum TransportError: Error, LocalizedError {
        case invalidIPAddress
        case invalidPort
        case networkError(NWError)
        case connectionCancelled

        public var errorDescription: String? {
            switch self {
            case .invalidIPAddress:
                return "Invalid IP address or unsupported IP version."
            case .invalidPort:
                return "Port 0 is not valid for an outbound TCP connection."
            case .networkError(let error):
                return "Network error: \(error.localizedDescription)"
            case .connectionCancelled:
                return "The network connection was cancelled."
            }
        }
    }
    
    private final class ConnectionHandle: @unchecked Sendable {
        let connection: NWConnection
        let queue: DispatchQueue

        init(connection: NWConnection, queue: DispatchQueue) {
            self.connection = connection
            self.queue = queue
        }

        func cancel() {
            connection.cancel()
        }

        deinit {
            connection.cancel()
        }
    }

    private final class ReceiveHandle: @unchecked Sendable {
        var iterator: AsyncThrowingStream<Data, Error>.Iterator

        init(stream: AsyncThrowingStream<Data, Error>) {
            iterator = stream.makeAsyncIterator()
        }

        func next() async throws -> Data? {
            try await iterator.next()
        }
    }

    private let handle: ConnectionHandle
    private let receiveHandle: ReceiveHandle
    public let incomingPackets: AsyncThrowingStream<Data, Error>

    public init(hostIP: any IPAddress, hostPort: UInt16) throws {
        guard let normalizedIP = AnyIPAddress(hostIP) else {
            throw TransportError.invalidIPAddress
        }

        let nwHost: NWEndpoint.Host
        switch normalizedIP {
        case .ipv4(let ipv4):
            guard let addr = Network.IPv4Address(ipv4.bytes) else {
                throw TransportError.invalidIPAddress
            }
            nwHost = .ipv4(addr)
        case .ipv6(let ipv6):
            guard let addr = Network.IPv6Address(ipv6.bytes) else {
                throw TransportError.invalidIPAddress
            }
            nwHost = .ipv6(addr)
        }

        guard let nwPort = NWEndpoint.Port(rawValue: hostPort) else {
            throw TransportError.invalidPort
        }

        let queue = DispatchQueue(
            label: "com.intelryzen.sock.network.\(UUID().uuidString)",
            qos: .userInitiated
        )
        let connection = NWConnection(host: nwHost, port: nwPort, using: .tcp)
        let connectionHandle = ConnectionHandle(connection: connection, queue: queue)
        self.handle = connectionHandle

        self.incomingPackets = AsyncThrowingStream { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed(let error):
                    continuation.finish(throwing: TransportError.networkError(error))
                case .cancelled:
                    continuation.finish()
                default:
                    break
                }
            }
            
            @Sendable func scheduleReceive() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, isComplete, error in
                    if let data = content, !data.isEmpty {
                        continuation.yield(data)
                    }

                    if let error = error {
                        continuation.finish(throwing: TransportError.networkError(error))
                        return
                    }

                    if isComplete {
                        //remote sent fin
                        continuation.finish()
                        return
                    }

                    scheduleReceive()
                }
            }

            continuation.onTermination = { @Sendable _ in
                connectionHandle.cancel()
            }

            connection.start(queue: queue)
            scheduleReceive()
        }
        self.receiveHandle = ReceiveHandle(stream: incomingPackets)
    }

    public func write(_ packet: Data) async throws {
        guard !packet.isEmpty else { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            handle.connection.send(
                content: packet,
                completion: .contentProcessed { error in
                    if let error = error {
                        continuation.resume(throwing: TransportError.networkError(error))
                    } else {
                        continuation.resume()
                    }
                }
            )
        }
    }

    public func read() async throws -> Data? {
        try await receiveHandle.next()
    }
}