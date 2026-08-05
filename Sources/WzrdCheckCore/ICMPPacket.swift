/// Pure ICMP echo packet construction and reply matching.
///
/// Sockets, timers, and I/O live in the app target; everything here is
/// deterministic byte-level work so it can be unit tested.
///
/// Wire facts this code relies on (Apple SimplePing semantics for
/// unprivileged SOCK_DGRAM ICMP sockets on macOS):
/// - IPv4 replies are delivered *with* the IP header prepended; the ICMP
///   message starts after the header length given in the first byte's IHL.
/// - IPv6 replies are delivered starting directly at the ICMPv6 header.
/// - For IPv4 the sender must compute the ICMP checksum; for ICMPv6 the
///   kernel computes it (it requires a pseudo-header), so it is sent as 0.
public enum ICMPPacket {

    public enum Family: Sendable, Equatable {
        case v4
        case v6

        var echoRequestType: UInt8 { self == .v4 ? 8 : 128 }
        var echoReplyType: UInt8 { self == .v4 ? 0 : 129 }
    }

    /// Payload bytes appended after the 8-byte ICMP echo header.
    public static let payloadSize = 24

    /// Builds a complete ICMP/ICMPv6 echo request datagram.
    public static func echoRequest(
        family: Family,
        identifier: UInt16,
        sequence: UInt16
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 8 + payloadSize)
        packet[0] = family.echoRequestType
        packet[1] = 0 // code
        // packet[2..3]: checksum, zero while summing
        packet[4] = UInt8(identifier >> 8)
        packet[5] = UInt8(identifier & 0xFF)
        packet[6] = UInt8(sequence >> 8)
        packet[7] = UInt8(sequence & 0xFF)
        for i in 0..<payloadSize {
            packet[8 + i] = UInt8((0x57 &+ i) & 0xFF) // arbitrary stable pattern
        }
        if family == .v4 {
            let sum = internetChecksum(packet)
            packet[2] = UInt8(sum >> 8)
            packet[3] = UInt8(sum & 0xFF)
        }
        return packet
    }

    /// True when `datagram` is an echo reply for exactly this identifier and
    /// sequence number. Anything else — stale sequence numbers from earlier
    /// rungs, other hosts' traffic, looped-back echo requests, ICMP errors,
    /// truncated junk — returns false and is discarded by the caller.
    public static func isMatchingEchoReply(
        _ datagram: [UInt8],
        family: Family,
        identifier: UInt16,
        sequence: UInt16
    ) -> Bool {
        var offset = 0
        if family == .v4 {
            // IPv4 replies arrive with the IP header still attached.
            guard let first = datagram.first, first >> 4 == 4 else { return false }
            offset = Int(first & 0x0F) * 4
            guard offset >= 20 else { return false }
        }
        guard datagram.count >= offset + 8 else { return false }
        guard datagram[offset] == family.echoReplyType, datagram[offset + 1] == 0 else {
            return false
        }
        let id = UInt16(datagram[offset + 4]) << 8 | UInt16(datagram[offset + 5])
        let seq = UInt16(datagram[offset + 6]) << 8 | UInt16(datagram[offset + 7])
        return id == identifier && seq == sequence
    }

    /// RFC 1071 internet checksum: one's-complement sum of big-endian 16-bit
    /// words (odd trailing byte padded with zero), folded and complemented.
    public static func internetChecksum(_ data: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count {
            sum &+= UInt32(data[i]) << 8 | UInt32(data[i + 1])
            i += 2
        }
        if i < data.count {
            sum &+= UInt32(data[i]) << 8
        }
        while sum > 0xFFFF {
            sum = (sum & 0xFFFF) &+ (sum >> 16)
        }
        return ~UInt16(sum)
    }
}
