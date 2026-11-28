import Foundation

public protocol IPPacket: Sendable {
    var srcIP: any IPAddress { get }
    var dstIP: any IPAddress { get }
    var protocolNumber: UInt8 { get }
    var payload: Data { get set }
    func serialize() -> Data
}

public enum IPPacketParser {
    public static func parse(_ data: Data) -> (any IPPacket)? {
        guard let firstByte = data.first else { return nil }
        switch firstByte >> 4 {
        case 4: return IPv4Packet.parse(data)
        case 6: return IPv6Packet.parse(data)
        default: return nil
        }
    }
}

public struct IPv4Packet: IPPacket {
    private let sourceAddress: IPv4Address
    private let destinationAddress: IPv4Address
    public var srcIP: any IPAddress { sourceAddress }
    public var dstIP: any IPAddress { destinationAddress }
    public var protocolNumber: UInt8
    public var payload: Data
    
    var srcIPData: Data { sourceAddress.bytes }
    var dstIPData: Data { destinationAddress.bytes }

    public init(srcIP: IPv4Address, dstIP: IPv4Address, protocolNumber: UInt8, payload: Data) {
        self.sourceAddress = srcIP
        self.destinationAddress = dstIP
        self.protocolNumber = protocolNumber
        self.payload = payload
    }

    public init(srcIP: UInt32, dstIP: UInt32, protocolNumber: UInt8, payload: Data) {
        self.init(srcIP: IPv4Address(srcIP), dstIP: IPv4Address(dstIP), protocolNumber: protocolNumber, payload: payload)
    }
    
    public static func parse(_ data: Data) -> IPv4Packet? {
        guard data.count >= 20 else { return nil }
        let ihl = Int(data[data.startIndex] & 0x0F) * 4
        guard ihl >= 20, data.count >= ihl else { return nil }
        
        let totalLength = Int(data.readUInt16(at: data.startIndex + 2))
        guard totalLength >= ihl, data.count >= totalLength else { return nil }
        
        guard
            let srcIP = IPv4Address(bytes: Data(data[(data.startIndex + 12)..<(data.startIndex + 16)])),
            let dstIP = IPv4Address(bytes: Data(data[(data.startIndex + 16)..<(data.startIndex + 20)]))
        else {
            return nil
        }

        return IPv4Packet(
            srcIP: srcIP,
            dstIP: dstIP,
            protocolNumber: data[data.startIndex + 9],
            payload: Data(data[(data.startIndex + ihl)..<(data.startIndex + totalLength)])
        )
    }
    
    public func serialize() -> Data {
        let totalLength = UInt16(20 + payload.count)
        var header = Data()
        header.append(0x45) // v4, 20bytes
        header.append(0x00) // 0 dscp, 0 exn
        header.writeUInt16(totalLength, at: header.endIndex)
        header.writeUInt16(0, at: header.endIndex) // no id
        header.writeUInt16(0x4000, at: header.endIndex) // dont fragment and offset
        header.append(64) // TTL
        header.append(protocolNumber) // 6
        header.writeUInt16(0, at: header.endIndex) //checksum placeholder
        header.append(sourceAddress.bytes)
        header.append(destinationAddress.bytes)
        
        let checksum = Self.headerChecksum(header)
        header.writeUInt16(checksum, at: 10)
        return header + payload
    }
    
    private static func headerChecksum(_ header: Data) -> UInt16 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: 20, by: 2) {
            sum += (UInt32(header[i]) << 8) | UInt32(header[i + 1])
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum)
    }
}