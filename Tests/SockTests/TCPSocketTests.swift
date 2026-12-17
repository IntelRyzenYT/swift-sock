
import Foundation
import Testing
@testable import Sock

/// NOTE:
///     Tests were written using generative AI.

@Suite("TCPSocket Tests")
struct TCPSocketTests {
    private func makeKey() -> TCPFlowKey {
        TCPFlowKey(
            localIP: IPv4Address(0x7F000001),
            localPort: 12345,
            remoteIP: IPv4Address(0x7F000001),
            remotePort: 54321
        )!
    }

    private func makeSocket(
        adapter: RecordingTransport,
        onClose: @escaping @Sendable () async -> Void = {}
    ) -> TCPSocket {
        TCPSocket(key: makeKey(), adapter: adapter, onClose: onClose)
    }

    private func parseSegment(_ packet: Data) throws -> TCPSegment {
        let ip = try #require(IPPacketParser.parse(packet))
        #expect(ip.protocolNumber == 6)

        return try #require(TCPSegment.parse(ip.payload))
    }

    private func establish(_ socket: TCPSocket, adapter: RecordingTransport) async throws {
        try await socket.initiateHandshake()

        let packets = await adapter.sentPackets()
        let syn = try parseSegment(try #require(packets.first))

        let synAck = TCPSegment(
            srcPort: 54321,
            dstPort: 12345,
            seq: 1000,
            ack: syn.seq &+ 1,
            flags: [.syn, .ack]
        )

        await socket.receive(synAck)
    }

    @Test("Initiates handshake by sending SYN")
    func testInitiateHandshake() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await socket.initiateHandshake()

        let packets = await adapter.sentPackets()
        let syn = try parseSegment(try #require(packets.first))

        #expect(syn.flags.contains(.syn))
        #expect(!syn.flags.contains(.ack))
        #expect(syn.srcPort == 12345)
        #expect(syn.dstPort == 54321)
    }

    @Test("Completes three-way handshake")
    func testHandshake() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        let packets = await adapter.sentPackets()
        #expect(packets.count == 2)

        let ack = try parseSegment(try #require(packets.last))

        #expect(ack.flags.contains(.ack))
        #expect(ack.ack == 1001)
    }

    @Test("Segments writes according to MSS")
    func testWriteSegmentsByMSS() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        let payload = Data(repeating: 0xAB, count: 3000)
        try await socket.write(payload)

        let packets = await adapter.sentPackets()
        let segments = try packets.dropFirst(2).map { try parseSegment($0) }

        #expect(segments.count == 3)
        #expect(segments.map(\.payload.count) == [1460, 1460, 80])

        let combined = segments.reduce(into: Data()) {
            $0.append($1.payload)
        }

        #expect(combined == payload)

        #expect(segments.allSatisfy { $0.flags.contains(.psh) })
        #expect(segments.allSatisfy { $0.flags.contains(.ack) })
    }

    @Test("Does not send empty payload")
    func testWriteEmptyData() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        let before = await adapter.sentPackets().count
        try await socket.write(Data())
        let after = await adapter.sentPackets().count

        #expect(before == after)
    }

    @Test("Delivers incoming payload")
    func testIncomingPayload() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        let payload = Data("Hello from the other side".utf8)

        let segment = TCPSegment(
            srcPort: 54321,
            dstPort: 12345,
            seq: 1001,
            ack: 0,
            flags: [.psh, .ack],
            payload: payload
        )

        await socket.receive(segment)

        let received = await socket.read()
        #expect(received == payload)
    }

    @Test("Acknowledges incoming payload")
    func testIncomingPayloadAcknowledgement() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        let payload = Data("Hello".utf8)

        await socket.receive(
            TCPSegment(
                srcPort: 54321,
                dstPort: 12345,
                seq: 1001,
                ack: 0,
                flags: [.psh, .ack],
                payload: payload
            )
        )

        let packets = await adapter.sentPackets()
        let ack = try parseSegment(try #require(packets.last))

        #expect(ack.flags.contains(.ack))
        #expect(ack.ack == 1006)
    }

    @Test("Ignores out-of-order payload")
    func testOutOfOrderPayload() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        let packetsBefore = await adapter.sentPackets().count

        await socket.receive(
            TCPSegment(
                srcPort: 54321,
                dstPort: 12345,
                seq: 2000,
                ack: 0,
                flags: [.psh, .ack],
                payload: Data("Out of order".utf8)
            )
        )

        let packetsAfter = await adapter.sentPackets().count
        #expect(packetsAfter == packetsBefore)
    }

    @Test("Remote FIN finishes incoming stream")
    func testRemoteFIN() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)

        try await establish(socket, adapter: adapter)

        var iterator = socket.inboundData.makeAsyncIterator()

        await socket.receive(
            TCPSegment(
                srcPort: 54321,
                dstPort: 12345,
                seq: 1001,
                ack: 0,
                flags: [.fin, .ack]
            )
        )

        let received = await iterator.next()
        #expect(received == nil)

        let packets = await adapter.sentPackets()
        let ack = try parseSegment(try #require(packets.last))

        #expect(ack.flags.contains(.ack))
        #expect(ack.ack == 1002)
    }

    @Test("RST terminates socket and invokes onClose")
    func testRST() async throws {
        let adapter = RecordingTransport()
        let counter = CloseCounter()

        let socket = makeSocket(adapter: adapter) {
            await counter.increment()
        }

        try await establish(socket, adapter: adapter)

        await socket.receive(
            TCPSegment(
                srcPort: 54321,
                dstPort: 12345,
                seq: 1001,
                ack: 0,
                flags: [.rst]
            )
        )

        let closeCount = await counter.count
        #expect(closeCount == 1)

        var iterator = socket.inboundData.makeAsyncIterator()
        let received = await iterator.next()
        #expect(received == nil)
    }

    private func establish(_ socket: TCPSocket, adapter: RecordingTransport, window: UInt16) async throws {
        try await socket.initiateHandshake()
        let syn = try parseSegment(try #require(await adapter.sentPackets().first))
        await socket.receive(
            TCPSegment(srcPort: 54321, dstPort: 12345, seq: 1000, ack: syn.seq &+ 1, flags: [.syn, .ack], windowSize: window)
        )
    }

    private func ack(_ value: UInt32, window: UInt16 = 65535) -> TCPSegment {
        TCPSegment(srcPort: 54321, dstPort: 12345, seq: 1001, ack: value, flags: [.ack], windowSize: window)
    }

    @Test("Waits for the peer window before sending more")
    func testWriteRespectsPeerWindow() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)
        try await establish(socket, adapter: adapter, window: 2920)

        let payload = Data(repeating: 0xCD, count: 5000)
        let writer = Task { try await socket.write(payload) }
        try await Task.sleep(for: .milliseconds(50))

        let first = try await adapter.sentPackets().dropFirst(2).map { try parseSegment($0) }
        #expect(first.map(\.payload.count) == [1460, 1460])

        await socket.receive(ack(first[1].seq &+ 1460, window: 2920))
        try await writer.value

        let all = try await adapter.sentPackets().dropFirst(2).map { try parseSegment($0) }
        #expect(all.map(\.payload.count) == [1460, 1460, 1460, 620])
        #expect(all.reduce(into: Data()) { $0.append($1.payload) } == payload)
    }

    @Test("Retransmits unacknowledged data")
    func testRetransmitsLostSegment() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)
        try await establish(socket, adapter: adapter)

        try await socket.write(Data("hello".utf8))
        try await Task.sleep(for: .milliseconds(600))

        let data = try await adapter.sentPackets().dropFirst(2).map { try parseSegment($0) }
        #expect(data.count >= 2)
        #expect(data.allSatisfy { $0.seq == data[0].seq && $0.payload == Data("hello".utf8) })
        await socket.close()
    }

    @Test("Does not retransmit acknowledged data")
    func testNoRetransmitAfterAck() async throws {
        let adapter = RecordingTransport()
        let socket = makeSocket(adapter: adapter)
        try await establish(socket, adapter: adapter)

        try await socket.write(Data("hello".utf8))
        let sent = try parseSegment(try #require(await adapter.sentPackets().last))
        await socket.receive(ack(sent.seq &+ 5))
        try await Task.sleep(for: .milliseconds(600))

        let data = try await adapter.sentPackets().dropFirst(2).map { try parseSegment($0) }.filter { !$0.payload.isEmpty }
        #expect(data.count == 1)
        await socket.close()
    }
}

// MARK: - Test Helpers

private actor RecordingTransport: RawIPTransport {
    nonisolated let incomingPackets = AsyncThrowingStream<Data, Error> { _ in }

    private var packets: [Data] = []

    func read() async throws -> Data? {
        nil
    }

    func write(_ packet: Data) async throws {
        packets.append(packet)
    }

    func sentPackets() -> [Data] {
        packets
    }
}

private actor CloseCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}
