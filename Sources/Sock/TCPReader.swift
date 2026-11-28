import Foundation

actor TCPReader {
    private var buffer: [Data] = []
    private var pendingRead: CheckedContinuation<Data?, Never>?
    private var isFinished = false

    func yield(_ data: Data) {
        if let continuation = pendingRead {
            pendingRead = nil
            continuation.resume(returning: data)
        } else {
            buffer.append(data)
        }
    }

    func read() async -> Data? {
        if !buffer.isEmpty {
            return buffer.removeFirst()
        }

        if isFinished {
            return nil
        }

        return await withCheckedContinuation { continuation in
            pendingRead = continuation
        }
    }

    func finish() {
        isFinished = true
        pendingRead?.resume(returning: nil)
        pendingRead = nil
    }
}