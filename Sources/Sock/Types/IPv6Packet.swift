import Foundation

public struct IPv6Packet: IPPacket {
    private let sourceAddress: IPv6Address
    private let destinationAddress: IPv6Address
    public var srcIP: any IPAddress { sourceAddress }
    public var dstIP: any IPAddress { destinationAddress }
    public var protocolNumber: UInt8
    public var payload: Data

    public init(srcIP: IPv6Address, dstIP: IPv6Address, protocolNumber: UInt8, payload: Data) {
        self.sourceAddress = srcIP
        self.destinationAddress = dstIP
        self.protocolNumber = protocolNumber
        self.payload = payload
    }

    public static func parse(_ data: Data) -> IPv6Packet? {
        guard data.count >= 40, data[data.startIndex] >> 4 == 6 else { return nil }
        let payloadLength = Int(data.readUInt16(at: data.startIndex + 4))
        let packetLength = 40 + payloadLength
        guard data.count >= packetLength else { return nil }

        let sourceStart = data.startIndex + 8
        let destinationStart = data.startIndex + 24
        guard
            let srcIP = IPv6Address(bytes: Data(data[sourceStart..<(sourceStart + 16)])),
            let dstIP = IPv6Address(bytes: Data(data[destinationStart..<(destinationStart + 16)]))
        else {
            return nil
        }

        return IPv6Packet(
            srcIP: srcIP,
            dstIP: dstIP,
            protocolNumber: data[data.startIndex + 6],
            payload: Data(data[(data.startIndex + 40)..<(data.startIndex + packetLength)])
        )
    }

    public func serialize() -> Data {
        var header = Data()
        header.append(contentsOf: [0x60, 0x00, 0x00, 0x00])
        header.writeUInt16(UInt16(payload.count), at: header.endIndex)
        header.append(protocolNumber)
        header.append(64)
        header.append(sourceAddress.bytes)
        header.append(destinationAddress.bytes)
        return header + payload
    }
}
