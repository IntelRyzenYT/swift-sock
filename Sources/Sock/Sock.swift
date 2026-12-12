import Foundation

public enum SockStackError: LocalizedError {
    case addressFamilyMismatch
    case connectionClosed
    case connectionNotEstablished
    case connectionTimedOut

    public var errorDescription: String? {
        switch self {
        case .addressFamilyMismatch:
            return "The TCP connection used mismatched IP address families."
        case .connectionClosed:
            return "The TCP connection closed before it was established."
        case .connectionNotEstablished:
            return "Cannot write to a TCP connection before it is established."
        case .connectionTimedOut:
            return "The TCP connection handshake timed out."
        }
    }
}