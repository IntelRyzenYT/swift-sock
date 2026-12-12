import Foundation

public actor TCPSocket {
    enum State { case closed, listen, synSent, synReceived, established, finWait1, closeWait, lastAck }
    
    let key: TCPFlowKey
    private let adapter: RawIPTransport
    private let onClose: @Sendable () async -> Void
    
    private var state: State = .closed
    private var sndNxt: UInt32 = UInt32.random(in: 1...UInt32.max)
    private var rcvNxt: UInt32 = 0
    private let inboundContinuation: AsyncStream<Data>.Continuation?
    private let reader: TCPReader
    private var connectionContinuation: CheckedContinuation<Void, Error>?
    private var connectionTimeoutTask: Task<Void, Never>?
    
    nonisolated let inboundData: AsyncStream<Data>
    
    init(key: TCPFlowKey, adapter: RawIPTransport, onClose: @escaping @Sendable () async -> Void) {
        self.key = key
        self.adapter = adapter
        self.onClose = onClose
        
        var continuation: AsyncStream<Data>.Continuation!
        self.inboundData = AsyncStream { continuation = $0 }
        self.inboundContinuation = continuation
        self.reader = TCPReader()
    }
    
    func initiateHandshake() async throws {
        state = .synSent
        try await transmit(flags: [.syn])
    }
    
    func waitUntilEstablished(timeout: Duration = .seconds(10)) async throws {
        if state == .established {
            return
        }
        guard state == .synSent || state == .synReceived else {
            throw SockStackError.connectionClosed
        }

        try await withCheckedThrowingContinuation { continuation in
            connectionContinuation = continuation
            connectionTimeoutTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                await self?.connectionTimedOut()
            }
        }
    }

    func acceptHandshake(synSegment: TCPSegment) async {
        rcvNxt = synSegment.seq &+ 1
        state = .synReceived
        try? await transmit(flags: [.syn, .ack])
    }
    
    public func write(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        guard state == .established else {
            throw SockStackError.connectionNotEstablished
        }
        //segment data by MSS before sending
        let mss = 1460
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + mss, data.endIndex)
            let chunk = Data(data[offset..<end])
            try await transmit(flags: [.psh, .ack], payload: chunk)
            offset = end
        }
    }
    
    public func read() async -> Data? {
       return await reader.read()
    }
    
    public func close() async {
        guard state == .established || state == .closeWait else { return }
        state = (state == .established) ? .finWait1 : .lastAck
        try? await transmit(flags: [.fin, .ack])
    }
    
    func receive(_ segment: TCPSegment) async {
        if segment.flags.contains(.rst) {
            await terminate()
            return
        }
        
        switch state {
        case .synSent:
            if segment.flags.contains([.syn, .ack]), segment.ack == sndNxt {
                rcvNxt = segment.seq &+ 1
                try? await transmit(flags: [.ack])
                markEstablished()
            }
            
        case .synReceived:
            if segment.flags.contains(.ack), segment.ack == sndNxt {
                markEstablished()
                if !segment.payload.isEmpty {
                    await handlePayload(segment)
                }
            }
            
        case .established:
            await handlePayload(segment)
            if segment.flags.contains(.fin) {
                rcvNxt &+= 1
                state = .closeWait
                try? await transmit(flags: [.ack])
                inboundContinuation?.finish()
            }
            
        case .finWait1, .lastAck:
            if segment.flags.contains(.ack) {
                await terminate()
            }
            
        default:
            break
        }
    }
    
    private func handlePayload(_ segment: TCPSegment) async {
        guard !segment.payload.isEmpty, segment.seq == rcvNxt else { return }

        rcvNxt &+= UInt32(segment.payload.count)

        await reader.yield(segment.payload)

        try? await transmit(flags: [.ack])
    }
    
    private func transmit(flags: TCPSegment.TCPFlags, payload: Data = Data()) async throws {
        let segment = TCPSegment(
            srcPort: key.localPort,
            dstPort: key.remotePort,
            seq: sndNxt,
            ack: rcvNxt,
            flags: flags,
            payload: payload
        )
        
        if flags.contains(.syn) || flags.contains(.fin) { sndNxt &+= 1 }
        sndNxt &+= UInt32(payload.count)
        
        let tcpBytes = segment.serialize(srcIP: key.localIP.bytes, dstIP: key.remoteIP.bytes)

        let ipPacket: any IPPacket
        switch (key.localIP, key.remoteIP) {
        case let (.ipv4(localIP), .ipv4(remoteIP)):
            ipPacket = IPv4Packet(srcIP: localIP, dstIP: remoteIP, protocolNumber: 6, payload: tcpBytes)
        case let (.ipv6(localIP), .ipv6(remoteIP)):
            ipPacket = IPv6Packet(srcIP: localIP, dstIP: remoteIP, protocolNumber: 6, payload: tcpBytes)
        default:
            throw SockStackError.addressFamilyMismatch
        }
        try await adapter.write(ipPacket.serialize())
    }
    
    private func markEstablished() {
        state = .established
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        let continuation = connectionContinuation
        connectionContinuation = nil
        continuation?.resume()
    }

    private func connectionTimedOut() async {
        guard state == .synSent || state == .synReceived else { return }
        await terminate(error: SockStackError.connectionTimedOut)
    }

    private func terminate(error: Error = SockStackError.connectionClosed) async {
        state = .closed
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        let continuation = connectionContinuation
        connectionContinuation = nil
        continuation?.resume(throwing: error)
        inboundContinuation?.finish()
        await onClose()
    }
}
