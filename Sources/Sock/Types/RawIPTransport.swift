import Foundation

public protocol RawIPTransport: Sendable {
    var incomingPackets: AsyncThrowingStream<Data, Error> { get }
    func sendPacket(_ packet: Data) async throws
}
