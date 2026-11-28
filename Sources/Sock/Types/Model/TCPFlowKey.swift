import Foundation

struct TCPFlowKey: Hashable, Sendable {
    let localIP: AnyIPAddress
    let localPort: UInt16
    let remoteIP: AnyIPAddress
    let remotePort: UInt16

    init?(localIP: any IPAddress, localPort: UInt16, remoteIP: any IPAddress, remotePort: UInt16) {
        guard
            let local = AnyIPAddress(localIP),
            let remote = AnyIPAddress(remoteIP),
            local.version == remote.version
        else {
            return nil
        }
        self.localIP = local
        self.localPort = localPort
        self.remoteIP = remote
        self.remotePort = remotePort
    }
}