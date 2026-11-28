import Foundation

public protocol IPAddress: Sendable {
    var bytes: Data { get }
    var version: UInt8 { get }
    init?(bytes: Data)
}

public struct IPv4Address: IPAddress, Hashable {
    public let bytes: Data
    public var version: UInt8 { 4 }

    public init?(bytes: Data) {
        guard bytes.count == 4 else { return nil }
        self.bytes = bytes
    }

    public init(_ value: UInt32) {
        self.bytes = Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ])
    }
}

public struct IPv6Address: IPAddress, Hashable {
    public let bytes: Data
    public var version: UInt8 { 6 }

    public init?(bytes: Data) {
        guard bytes.count == 16 else { return nil }
        self.bytes = bytes
    }
}

public enum AnyIPAddress: IPAddress, Hashable {
    case ipv4(IPv4Address)
    case ipv6(IPv6Address)

    public var bytes: Data {
        switch self {
        case .ipv4(let address): address.bytes
        case .ipv6(let address): address.bytes
        }
    }

    public var version: UInt8 {
        switch self {
        case .ipv4: 4
        case .ipv6: 6
        }
    }

    public init?(bytes: Data) {
        if let address = IPv4Address(bytes: bytes) {
            self = .ipv4(address)
        } else if let address = IPv6Address(bytes: bytes) {
            self = .ipv6(address)
        } else {
            return nil
        }
    }

    public init?(_ address: any IPAddress) {
        switch address.version {
        case 4:
            guard let ipv4 = IPv4Address(bytes: address.bytes) else { return nil }
            self = .ipv4(ipv4)
        case 6:
            guard let ipv6 = IPv6Address(bytes: address.bytes) else { return nil }
            self = .ipv6(ipv6)
        default:
            return nil
        }
    }
}
