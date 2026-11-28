import Foundation

struct TCPSegment {
    struct TCPFlags: OptionSet {
        let rawValue: UInt16 
        
        static let fin = TCPFlags(rawValue: 1 << 0)
        static let syn = TCPFlags(rawValue: 1 << 1)
        static let rst = TCPFlags(rawValue: 1 << 2)
        static let psh = TCPFlags(rawValue: 1 << 3)
        static let ack = TCPFlags(rawValue: 1 << 4)
        static let urg = TCPFlags(rawValue: 1 << 5)
        static let ece = TCPFlags(rawValue: 1 << 6)
        static let cwr = TCPFlags(rawValue: 1 << 7)
        static let ns  = TCPFlags(rawValue: 1 << 8)
    }

    var srcPort: UInt16
    var dstPort: UInt16
    var seq: UInt32
    var ack: UInt32
    
    var dataOff: UInt8
    var reserved: UInt8
    var flags: TCPFlags 
    
    var windowSize: UInt16
    var checksum: UInt16
    var urgentPointer: UInt16
    var options: Data
    var payload: Data
    
    init(
        srcPort: UInt16,
        dstPort: UInt16,
        seq: UInt32,
        ack: UInt32,
        flags: TCPFlags,
        windowSize: UInt16 = 65535,
        checksum: UInt16 = 0,
        urgentPointer: UInt16 = 0,
        options: Data = Data(),
        payload: Data = Data()
    ) {
        self.srcPort = srcPort
        self.dstPort = dstPort
        self.seq = seq
        self.ack = ack
        self.flags = flags
        self.windowSize = windowSize
        self.checksum = checksum
        self.urgentPointer = urgentPointer
        self.options = options
        self.payload = payload
        self.reserved = 0
        self.dataOff = UInt8(5 + (options.count / 4))
    }
    
    func serialize(srcIP: Data, dstIP: Data) -> Data {
        let paddedOptions = options.count % 4 == 0
                ? options
                : options + Data(count: 4 - options.count % 4)
        
        let dataoff = UInt16(5 + (paddedOptions.count / 4))
        let offsetFlags: UInt16 = (dataoff << 12)
                                   | (UInt16(reserved & 0x07) << 9)
                                   | (flags.rawValue & 0x01FF)
                        
        var segment = Data()
        segment.writeUInt16(srcPort, at: segment.endIndex)
        segment.writeUInt16(dstPort, at: segment.endIndex)
        segment.writeUInt32(seq, at: segment.endIndex)
        segment.writeUInt32(ack, at: segment.endIndex)
        segment.writeUInt16(offsetFlags, at: segment.endIndex)
        segment.writeUInt16(windowSize, at: segment.endIndex)
        
        let checksumOffset = segment.endIndex
        segment.writeUInt16(UInt16(0), at: segment.endIndex)
        segment.writeUInt16(urgentPointer, at: segment.endIndex)
        segment.append(paddedOptions)
        segment.append(payload)
        
        let checksum = Self.calculateChecksum(srcIP: srcIP, dstIP: dstIP, tcpSegment: segment)
        
        segment.writeUInt16(checksum, at: checksumOffset)
        
        return segment
    }
    
    private static func calculateChecksum(srcIP: Data, dstIP: Data, tcpSegment: Data) -> UInt16 {
        guard srcIP.count == dstIP.count else { fatalError("Source IP and Destination IP have mismatched byte counts")}
        let count = srcIP.count
        
        var pseudoHeader = Data()
        pseudoHeader.append(srcIP)
        pseudoHeader.append(dstIP)
        
        if count == 4 { // ipv4
            pseudoHeader.append(0)
            pseudoHeader.append(6 /*tcp protocol*/)
            pseudoHeader.writeUInt16(UInt16(tcpSegment.count), at: pseudoHeader.endIndex)
        } else if count == 16 { // ipv6
            pseudoHeader.writeUInt32(UInt32(tcpSegment.count), at: pseudoHeader.endIndex)
            pseudoHeader.append(contentsOf: [0, 0, 0, 6])
        } else { // how
            fatalError("IP Addresses were neither IPv4 nor IPv6")
        }
        
        var checksumData = pseudoHeader + tcpSegment
        if checksumData.count % 2 != 0 {
            checksumData.append(0) //pad with 0
        }
        
        var sum: UInt32 = 0
        for i in stride(from: 0, to: checksumData.count, by: 2) {
            let word = (UInt32(checksumData[i]) << 8) | UInt32(checksumData[i + 1])
            sum += word
        }
        
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        
        return ~UInt16(sum)
    }
    
    static func parse(_ tcpData: Data) -> TCPSegment? {
        guard tcpData.count >= 20 else { return nil }

        let base = tcpData.startIndex
        
        let offsetAndFlags = tcpData.readUInt16(at: base + 12)
        let dataOff = UInt8((offsetAndFlags >> 12) & 0x0F)
        let reserved = UInt8((offsetAndFlags >> 9) & 0x07)
        let flags = TCPFlags(rawValue: offsetAndFlags & 0x01FF)
        
        let tcpHeaderLength = Int(dataOff) * 4
        guard tcpHeaderLength >= 20, tcpData.count >= tcpHeaderLength else { return nil }
        
        let optionsStart = base + 20
        let payloadStart = base + tcpHeaderLength
        
        let options = Data(tcpData[optionsStart..<payloadStart])
        let payload = Data(tcpData[payloadStart...])
        
        var segment = TCPSegment(
            srcPort: tcpData.readUInt16(at: base),
            dstPort: tcpData.readUInt16(at: base + 2),
            seq: tcpData.readUInt32(at: base + 4),
            ack: tcpData.readUInt32(at: base + 8),
            flags: flags,
            windowSize: tcpData.readUInt16(at: base + 14),
            checksum: tcpData.readUInt16(at: base + 16),
            urgentPointer: tcpData.readUInt16(at: base + 18),
            options: options,
            payload: payload
        )
        segment.dataOff = dataOff
        segment.reserved = reserved
        
        return segment
    }

}