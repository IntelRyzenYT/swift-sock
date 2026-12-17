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

    private struct PendingSegment {
        let seq: UInt32
        let payload: Data
        var sentAt: ContinuousClock.Instant
        var retries = 0
    }

    private static let mss = 1460
    private static let minimumRTO: Duration = .milliseconds(300)
    private static let maximumRTO: Duration = .seconds(5)
    private static let maximumRetries = 8

    private var sndUna: UInt32 = 0
    private var sndWnd: UInt32 = UInt32(TCPSocket.mss)
    private var pending: [PendingSegment] = []
    private var duplicateAcks = 0
    private var rto: Duration = TCPSocket.minimumRTO
    private var windowWaiters: [CheckedContinuation<Void, Error>] = []
    private var retransmitTask: Task<Void, Never>?
    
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
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + Self.mss, data.endIndex)
            let chunk = Data(data[offset..<end])
            try await waitForWindow(chunk.count)
            let seq = sndNxt
            try await transmit(flags: [.psh, .ack], payload: chunk)
            pending.append(PendingSegment(seq: seq, payload: chunk, sentAt: .now))
            offset = end
        }
    }

    private var bytesInFlight: UInt32 { sndNxt &- sndUna }

    private func waitForWindow(_ count: Int) async throws {
        while state == .established || state == .closeWait {
            if bytesInFlight == 0 || bytesInFlight &+ UInt32(count) <= sndWnd {
                return
            }
            try await withCheckedThrowingContinuation { windowWaiters.append($0) }
        }
        throw SockStackError.connectionClosed
    }

    private func wakeWindowWaiters(throwing error: Error? = nil) {
        let waiters = windowWaiters
        windowWaiters.removeAll()
        for waiter in waiters {
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume()
            }
        }
    }

    private func handleAck(_ segment: TCPSegment) {
        guard segment.flags.contains(.ack) else { return }
        sndWnd = UInt32(segment.windowSize)
        let advanced = Int32(bitPattern: segment.ack &- sndUna)
        let ahead = Int32(bitPattern: sndNxt &- segment.ack)

        if advanced > 0 && ahead >= 0 {
            sndUna = segment.ack
            pending.removeAll { Int32(bitPattern: segment.ack &- ($0.seq &+ UInt32($0.payload.count))) >= 0 }
            duplicateAcks = 0
            rto = Self.minimumRTO
        } else if advanced == 0 && segment.payload.isEmpty && !pending.isEmpty {
            duplicateAcks += 1
            if duplicateAcks == 3 {
                Task { await self.retransmitOldest() }
            }
        }
        wakeWindowWaiters()
    }

    private func startRetransmitTimer() {
        retransmitTask?.cancel()
        retransmitTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                await self?.checkRetransmit()
            }
        }
    }

    private func checkRetransmit() async {
        guard let oldest = pending.first, ContinuousClock.now - oldest.sentAt >= rto else { return }
        guard oldest.retries < Self.maximumRetries else {
            await terminate(error: SockStackError.connectionTimedOut)
            return
        }
        rto = min(rto * 2, Self.maximumRTO)
        await retransmitOldest()
    }

    private func retransmitOldest() async {
        guard !pending.isEmpty else { return }
        pending[0].retries += 1
        pending[0].sentAt = .now
        let segment = pending[0]
        try? await send(seq: segment.seq, flags: [.psh, .ack], payload: segment.payload)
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
                sndUna = sndNxt
                sndWnd = UInt32(segment.windowSize)
                try? await transmit(flags: [.ack])
                markEstablished()
            }
            
        case .synReceived:
            if segment.flags.contains(.ack), segment.ack == sndNxt {
                sndUna = sndNxt
                sndWnd = UInt32(segment.windowSize)
                markEstablished()
                if !segment.payload.isEmpty {
                    await handlePayload(segment)
                }
            }
            
        case .established, .closeWait:
            handleAck(segment)
            guard state == .established else { break }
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
        let seq = sndNxt
        if flags.contains(.syn) || flags.contains(.fin) { sndNxt &+= 1 }
        sndNxt &+= UInt32(payload.count)
        try await send(seq: seq, flags: flags, payload: payload)
    }

    private func send(seq: UInt32, flags: TCPSegment.TCPFlags, payload: Data) async throws {
        let segment = TCPSegment(
            srcPort: key.localPort,
            dstPort: key.remotePort,
            seq: seq,
            ack: rcvNxt,
            flags: flags,
            payload: payload
        )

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
        startRetransmitTimer()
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
        retransmitTask?.cancel()
        retransmitTask = nil
        pending.removeAll()
        wakeWindowWaiters(throwing: error)
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        let continuation = connectionContinuation
        connectionContinuation = nil
        continuation?.resume(throwing: error)
        inboundContinuation?.finish()
        await onClose()
    }
}
