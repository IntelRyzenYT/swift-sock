import Foundation

public protocol RawIPTransport: Sendable {
    func read() async throws -> Data?
    func write(_ data: Data) async throws
}
