import Testing
import WzrdCheckCore

@Suite("ICMP packet construction and matching")
struct ICMPPacketTests {

    @Test("Internet checksum matches the classic RFC 1071 example")
    func checksumVector() {
        // Words 0x0001, 0xF203, 0xF4F5, 0xF6F7 -> folded sum 0xDDF2 -> ~ = 0x220D
        let data: [UInt8] = [0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]
        #expect(ICMPPacket.internetChecksum(data) == 0x220D)
    }

    @Test("Checksum handles an odd trailing byte")
    func checksumOddLength() {
        // 0x0100 + 0x0200 (padded) = 0x0300 -> ~ = 0xFCFF
        let data: [UInt8] = [0x01, 0x00, 0x02]
        #expect(ICMPPacket.internetChecksum(data) == 0xFCFF)
    }

    @Test("A built IPv4 echo request verifies to checksum zero")
    func v4PacketChecksumIsValid() {
        let packet = ICMPPacket.echoRequest(family: .v4, identifier: 0xBEEF, sequence: 42)
        #expect(packet[0] == 8)
        #expect(packet[1] == 0)
        // Re-summing a packet that already contains its checksum yields 0.
        #expect(ICMPPacket.internetChecksum(packet) == 0)
    }

    @Test("IPv6 requests leave the checksum to the kernel")
    func v6PacketFields() {
        let packet = ICMPPacket.echoRequest(family: .v6, identifier: 0x1234, sequence: 7)
        #expect(packet[0] == 128)
        #expect(packet[2] == 0 && packet[3] == 0)
        #expect(packet[4] == 0x12 && packet[5] == 0x34)
        #expect(packet[6] == 0x00 && packet[7] == 0x07)
        #expect(packet.count == 8 + ICMPPacket.payloadSize)
    }

    @Test("IPv4 reply with IP header attached matches id + seq")
    func v4ReplyParsing() {
        var reply = [UInt8](repeating: 0, count: 20) // minimal IP header
        reply[0] = 0x45 // version 4, IHL 5 (20 bytes)
        reply += [0, 0, 0, 0, 0xBE, 0xEF, 0x00, 0x2A] // type 0, code 0, id, seq
        reply += [UInt8](repeating: 0xAA, count: 8)

        #expect(ICMPPacket.isMatchingEchoReply(reply, family: .v4, identifier: 0xBEEF, sequence: 42))
        #expect(!ICMPPacket.isMatchingEchoReply(reply, family: .v4, identifier: 0xBEEF, sequence: 41))
        #expect(!ICMPPacket.isMatchingEchoReply(reply, family: .v4, identifier: 0xBEEE, sequence: 42))
    }

    @Test("IPv4 reply respects a longer IHL (IP options present)")
    func v4ReplyWithOptions() {
        var reply = [UInt8](repeating: 0, count: 24) // 24-byte header
        reply[0] = 0x46 // version 4, IHL 6 (24 bytes)
        reply += [0, 0, 0, 0, 0x00, 0x01, 0x00, 0x01]
        #expect(ICMPPacket.isMatchingEchoReply(reply, family: .v4, identifier: 1, sequence: 1))
    }

    @Test("IPv6 reply starts at the ICMPv6 header")
    func v6ReplyParsing() {
        let reply: [UInt8] = [129, 0, 0, 0, 0x12, 0x34, 0x00, 0x07]
        #expect(ICMPPacket.isMatchingEchoReply(reply, family: .v6, identifier: 0x1234, sequence: 7))
        #expect(!ICMPPacket.isMatchingEchoReply(reply, family: .v6, identifier: 0x1234, sequence: 8))
    }

    @Test("Looped-back echo requests and ICMP errors are not replies")
    func nonReplyTypesRejected() {
        // Our own IPv4 echo request seen on loopback (with IP header).
        var loopback = [UInt8](repeating: 0, count: 20)
        loopback[0] = 0x45
        loopback += ICMPPacket.echoRequest(family: .v4, identifier: 5, sequence: 5)
        #expect(!ICMPPacket.isMatchingEchoReply(loopback, family: .v4, identifier: 5, sequence: 5))

        // IPv6 destination-unreachable (type 1).
        let unreachable: [UInt8] = [1, 0, 0, 0, 0x00, 0x05, 0x00, 0x05]
        #expect(!ICMPPacket.isMatchingEchoReply(unreachable, family: .v6, identifier: 5, sequence: 5))

        // Our own IPv6 echo request (type 128) looped back.
        let v6Request = ICMPPacket.echoRequest(family: .v6, identifier: 5, sequence: 5)
        #expect(!ICMPPacket.isMatchingEchoReply(v6Request, family: .v6, identifier: 5, sequence: 5))
    }

    @Test("Truncated or garbage datagrams are rejected")
    func truncatedRejected() {
        #expect(!ICMPPacket.isMatchingEchoReply([], family: .v4, identifier: 1, sequence: 1))
        #expect(!ICMPPacket.isMatchingEchoReply([0x45, 0, 0], family: .v4, identifier: 1, sequence: 1))
        #expect(!ICMPPacket.isMatchingEchoReply([129, 0, 0], family: .v6, identifier: 1, sequence: 1))
        // IPv4 datagram claiming an impossible IHL.
        var bogus = [UInt8](repeating: 0, count: 30)
        bogus[0] = 0x41 // IHL 1 -> 4 bytes, invalid
        #expect(!ICMPPacket.isMatchingEchoReply(bogus, family: .v4, identifier: 1, sequence: 1))
        // Version 6 nibble in a v4 parse.
        var wrongVersion = [UInt8](repeating: 0, count: 30)
        wrongVersion[0] = 0x65
        #expect(!ICMPPacket.isMatchingEchoReply(wrongVersion, family: .v4, identifier: 1, sequence: 1))
    }
}
