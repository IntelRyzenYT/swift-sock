import Foundation

public protocol IPAddress: Sendable {
    var bytes: Data { get }
    var version: UInt8 { get }
    init?(bytes: Data)
    init?(string: String)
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
    
    public init?(string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        
        var parsedBytes = [UInt8]()
        parsedBytes.reserveCapacity(4)
        
        for part in parts {
            if part.count > 1 && part.first == "0" {
                return nil
            }
            guard let byte = UInt8(part) else {
                return nil
            }
            parsedBytes.append(byte)
        }
        
        self.bytes = Data(parsedBytes)
    }
}

public struct IPv6Address: IPAddress, Hashable {
    public let bytes: Data
    public var version: UInt8 { 6 }

    public init?(bytes: Data) {
        guard bytes.count == 16 else { return nil }
        self.bytes = bytes
    }

    public init?(string: String) {
        // 1. Strip optional zone index (e.g., "%en0" or "%1")
        let zoneParts = string.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard let addressPart = zoneParts.first, !addressPart.isEmpty else { return nil }
        if zoneParts.count == 2 && zoneParts[1].isEmpty { return nil }

        // 2. Check for "::" zero-compression (at most one "::" allowed)
        let doubleColonComponents = addressPart.components(separatedBy: "::")
        guard doubleColonComponents.count <= 2 else { return nil }

        let hasCompression = doubleColonComponents.count == 2
        let leftRaw = doubleColonComponents[0]
        let rightRaw = hasCompression ? doubleColonComponents[1] : ""

        let leftGroups = leftRaw.isEmpty ? [] : leftRaw.split(separator: ":", omittingEmptySubsequences: false)
        var rightGroups = rightRaw.isEmpty ? [] : rightRaw.split(separator: ":", omittingEmptySubsequences: false)

        // Check for embedded IPv4 suffix (e.g., "::ffff:192.168.1.1")
        var ipv4Bytes: [UInt8]? = nil
        if let lastGroup = rightGroups.last, lastGroup.contains(".") {
            guard let ipv4 = IPv4Address(string: String(lastGroup)) else { return nil }
            ipv4Bytes = Array(ipv4.bytes)
            rightGroups.removeLast()
        } else if !hasCompression, let lastGroup = leftGroups.last, lastGroup.contains(".") {
            guard let ipv4 = IPv4Address(string: String(lastGroup)) else { return nil }
            ipv4Bytes = Array(ipv4.bytes)
        }
        
        let effectiveLeftGroups = (!hasCompression && ipv4Bytes != nil)
            ? Array(leftGroups.dropLast())
            : Array(leftGroups)
        
        let ipv4GroupCount = ipv4Bytes != nil ? 2 : 0
        let explicitGroups = effectiveLeftGroups.count + rightGroups.count + ipv4GroupCount

        if hasCompression {
            guard explicitGroups < 8 else { return nil }
        } else {
            guard explicitGroups == 8 else { return nil }
        }

        let missingZeroGroups = 8 - explicitGroups
        
        var resultBytes = [UInt8]()
        resultBytes.reserveCapacity(16)

        func appendHexGroups(_ groups: [Substring]) -> Bool {
            for group in groups {
                guard (1...4).contains(group.count),
                      let value = UInt16(group, radix: 16) else {
                    return false
                }
                resultBytes.append(UInt8((value >> 8) & 0xFF))
                resultBytes.append(UInt8(value & 0xFF))
            }
            return true
        }

        guard appendHexGroups(effectiveLeftGroups) else { return nil }

        for _ in 0..<missingZeroGroups {
            resultBytes.append(0)
            resultBytes.append(0)
        }

        guard appendHexGroups(rightGroups) else { return nil }

        if let ipv4Bytes = ipv4Bytes {
            resultBytes.append(contentsOf: ipv4Bytes)
        }

        guard resultBytes.count == 16 else { return nil }
        self.bytes = Data(resultBytes)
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
    
    public init?(string: String) {
        if let ipv4 = IPv4Address(string: string) {
            self = .ipv4(ipv4)
        } else if let ipv6 = IPv6Address(string: string) {
            self = .ipv6(ipv6)
        } else {
            return nil
        }
    }
}
