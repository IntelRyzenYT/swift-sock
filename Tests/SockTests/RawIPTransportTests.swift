import Foundation
import Testing
@testable import Sock

/// NOTE:
///     Tests were written using generative AI.

@Suite("RawIPTransport Loopback Tests")
struct RawIPTransportTests {

    @Test("Round-trip echo over IPv4 loopback")
    func testEchoRoundTrip() async throws {
        let server = try await LocalTCPEchoServer()
        defer { server.stop() }

        let loopbackIP = IPv4Address(0x7F000001)
        let transport = try NetworkIPTransport(hostIP: loopbackIP, hostPort: server.port)

        let payload = Data("Hello, TCP transport!".utf8)
        try await transport.send(payload)

        let received = try await transport.read()

        #expect(received == payload)
    }

    @Test("Multiple sequential packets preserve byte stream")
    func testMultiplePackets() async throws {
        let server = try await LocalTCPEchoServer()
        defer { server.stop() }

        let loopbackIP = IPv4Address(0x7F000001)
        let transport = try NetworkIPTransport(hostIP: loopbackIP, hostPort: server.port)

        let messages = ["Packet 1", "Packet 2", "Packet 3"].map { Data($0.utf8) }
        var expectedBytes = Data()
        for msg in messages {
            expectedBytes.append(msg)
            try await transport.send(msg)
        }
        
        var receivedBytes = Data()
        while receivedBytes.count < expectedBytes.count {
            receivedBytes.append(try await transport.read())
        }

        #expect(receivedBytes == expectedBytes)
    }

    @Test("Server closing connection finishes incomingPackets cleanly")
    func testServerDisconnectFinishesStream() async throws {
        let server = try await LocalTCPEchoServer()
        let loopbackIP = IPv4Address(0x7F000001)
        let transport = try NetworkIPTransport(hostIP: loopbackIP, hostPort: server.port)
        
        try await transport.send(Data([0x01]))
        _ = try await transport.read()
        
        server.stop()

        do {
            _ = try await transport.read()
            Issue.record("Expected the transport read to fail after the server disconnected")
        } catch {
            #expect(error is NetworkIPTransport.TransportError)
        }
    }
}