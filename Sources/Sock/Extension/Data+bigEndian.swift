import Foundation

extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        let idx = startIndex + offset
        return (UInt16(self[idx]) << 8) | UInt16(self[idx + 1])
    }

    func readUInt32(at offset: Int) -> UInt32 {
        let idx = startIndex + offset
        return (UInt32(self[idx]) << 24) | (UInt32(self[idx + 1]) << 16)
             | (UInt32(self[idx + 2]) << 8) | UInt32(self[idx + 3])
    }

    mutating func writeUInt16(_ value: UInt16, at offset: Int) {
        let idx = startIndex + offset
        if idx == endIndex {
            append(contentsOf: [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
            return
        }
        self[idx] = UInt8((value >> 8) & 0xFF)
        self[idx + 1] = UInt8(value & 0xFF)
    }

    mutating func writeUInt32(_ value: UInt32, at offset: Int) {
        let idx = startIndex + offset
        if idx == endIndex {
            append(contentsOf: [
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF)
            ])
            return
        }
        self[idx] = UInt8((value >> 24) & 0xFF)
        self[idx + 1] = UInt8((value >> 16) & 0xFF)
        self[idx + 2] = UInt8((value >> 8) & 0xFF)
        self[idx + 3] = UInt8(value & 0xFF)
    }
}