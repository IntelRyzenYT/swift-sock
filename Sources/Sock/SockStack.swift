import Foundation

public actor SockStack {
    private let adapter: RawIPTransport
    private var sockets: [TCPFlowKey: TCPSocket] = [:]
    private var listenerContinuation: AsyncStream<TCPSocket>.Continuation?
    private var receiveTask: Task<Void, Never>?
    
    nonisolated let acceptedSockets: AsyncStream<TCPSocket>
    
    public init(adapter: RawIPTransport) {
        self.adapter = adapter
        var continuation: AsyncStream<TCPSocket>.Continuation!
        self.acceptedSockets = AsyncStream { continuation = $0 }
        self.listenerContinuation = continuation
    }
    
    public func start() {
        guard receiveTask == nil else { return }
        receiveTask = Task { [weak self] in
            guard let self = self else { return }

            while !Task.isCancelled {
                do {
                    guard let rawPacket = try await adapter.read() else {
                        await self.shutdown()
                        return
                    }
                    await self.route(rawPacket)
                } catch {
                    await self.shutdown()
                    return
                }
            }
        }
    }
    
    public func connect(localIP: any IPAddress, localPort: UInt16, remoteIP: any IPAddress, remotePort: UInt16) async throws -> TCPSocket {
        guard let key = TCPFlowKey(localIP: localIP, localPort: localPort, remoteIP: remoteIP, remotePort: remotePort) else {
            throw SockStackError.addressFamilyMismatch
        }
        let socket = TCPSocket(key: key, adapter: self.adapter, onClose: { [weak self] in
            await self?.removeSocket(for: key)
        })
        sockets[key] = socket
        do {
            try await socket.initiateHandshake()
            try await socket.waitUntilEstablished()
            return socket
        } catch {
            sockets.removeValue(forKey: key)
            throw error
        }
    }

    public func connect(localIP: UInt32, localPort: UInt16, remoteIP: UInt32, remotePort: UInt16) async throws -> TCPSocket {
        try await connect(
            localIP: IPv4Address(localIP),
            localPort: localPort,
            remoteIP: IPv4Address(remoteIP),
            remotePort: remotePort
        )
    }
    
    private func route(_ rawPacket: Data) async  {
        guard let ip = IPPacketParser.parse(rawPacket), ip.protocolNumber == 6 else { return }
        guard let segment = TCPSegment.parse(ip.payload) else { return }
        
        guard let key = TCPFlowKey(localIP: ip.dstIP, localPort: segment.dstPort, remoteIP: ip.srcIP, remotePort: segment.srcPort) else { return }
        
        if let socket = sockets[key] {
            await socket.receive(segment)
        } else if segment.flags.contains(.syn) && !segment.flags.contains(.ack) {
            let socket = TCPSocket(key: key, adapter: adapter, onClose: { [weak self] in
                await self?.removeSocket(for: key)
            })
            sockets[key] = socket
            await socket.acceptHandshake(synSegment: segment)
            listenerContinuation?.yield(socket)
        }
        
    } 
    
    private func sendReset(for key: TCPFlowKey, incoming: TCPSegment) async {
        let rst = TCPSegment(
            srcPort: key.localPort,
            dstPort: key.remotePort,
            seq: incoming.flags.contains(.ack) ? incoming.ack : 0,
            ack: incoming.seq &+ UInt32(incoming.payload.count) &+ (incoming.flags.contains(.syn) ? 1 : 0),
            flags: incoming.flags.contains(.ack) ? [.rst] : [.rst, .ack]
        )
        
        let payload = rst.serialize(srcIP: key.localIP.bytes, dstIP: key.remoteIP.bytes)
        let ip: any IPPacket
        switch (key.localIP, key.remoteIP) {
        case let (.ipv4(localIP), .ipv4(remoteIP)):
            ip = IPv4Packet(srcIP: localIP, dstIP: remoteIP, protocolNumber: 6, payload: payload)
        case let (.ipv6(localIP), .ipv6(remoteIP)):
            ip = IPv6Packet(srcIP: localIP, dstIP: remoteIP, protocolNumber: 6, payload: payload)
        default:
            return
        }
        try? await adapter.write(ip.serialize())
    }

    private func removeSocket(for key: TCPFlowKey) {
        sockets.removeValue(forKey: key)
    }
    
    private func shutdown() {
        listenerContinuation?.finish()
        sockets.removeAll()
    }
}
