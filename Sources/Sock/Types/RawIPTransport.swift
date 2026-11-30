import Foundation

public protocol RawIPTransport: Sendable {
    func read() async throws -> Data
    func send(_ data: Data) async throws
}
