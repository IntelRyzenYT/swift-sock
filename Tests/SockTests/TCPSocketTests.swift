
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

        var iterator = socket.inboundData.makeAsyncIterator()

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

        let received = await iterator.next()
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
}

// MARK: - Test Helpers

private actor RecordingTransport: RawIPTransport {
    nonisolated let incomingPackets = AsyncThrowingStream<Data, Error> { _ in }

    private var packets: [Data] = []

    func sendPacket(_ packet: Data) async throws {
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
