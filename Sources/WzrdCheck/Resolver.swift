import Darwin
import Foundation
import WzrdCheckCore

/// A validated, probe-ready destination address.
struct ResolvedAddress: Sendable {
    var family: Int32          // AF_INET or AF_INET6
    var length: socklen_t
    var storage: sockaddr_storage
    var numericHost: String    // canonical numeric form, for display

    var packetFamily: ICMPPacket.Family {
        family == AF_INET6 ? .v6 : .v4
    }
}

enum HostValidationError: LocalizedError, Equatable {
    case empty
    case unresolvable(String)
    case duplicate(String)
    case tooManyHosts(max: Int)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Enter an IP address or hostname."
        case .unresolvable(let host):
            return "“\(host)” is not a valid address and does not resolve in DNS."
        case .duplicate(let host):
            return "“\(host)” is already being monitored."
        case .tooManyHosts(let max):
            return "At most \(max) hosts can be monitored."
        }
    }
}

/// Resolves user input to a socket address. Numeric IPv4/IPv6 literals are
/// accepted without touching DNS; anything else must resolve via DNS or the
/// input is rejected.
enum Resolver {

    static func resolve(_ host: String) async throws -> ResolvedAddress {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HostValidationError.empty }
        // getaddrinfo blocks; keep it off the cooperative thread pool.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try resolveSync(trimmed) })
            }
        }
    }

    static func resolveSync(_ host: String) throws -> ResolvedAddress {
        // Fast path: numeric literal (also handles IPv6 zone IDs like fe80::1%en0).
        if let literal = try? query(host, flags: AI_NUMERICHOST) {
            return literal
        }
        return try query(host, flags: AI_ADDRCONFIG)
    }

    private static func query(_ host: String, flags: Int32) throws -> ResolvedAddress {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = flags

        var list: UnsafeMutablePointer<addrinfo>?
        guard Darwin.getaddrinfo(host, nil, &hints, &list) == 0, let head = list else {
            throw HostValidationError.unresolvable(host)
        }
        defer { freeaddrinfo(head) }

        var node: UnsafeMutablePointer<addrinfo>? = head
        while let current = node {
            let info = current.pointee
            if info.ai_family == AF_INET || info.ai_family == AF_INET6, let sa = info.ai_addr {
                var storage = sockaddr_storage()
                let copyLength = min(Int(info.ai_addrlen), MemoryLayout<sockaddr_storage>.size)
                withUnsafeMutableBytes(of: &storage) { destination in
                    destination.copyMemory(
                        from: UnsafeRawBufferPointer(start: sa, count: copyLength)
                    )
                }

                var nameBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let numeric: String
                if getnameinfo(sa, info.ai_addrlen, &nameBuffer, socklen_t(nameBuffer.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let bytes = nameBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    numeric = String(decoding: bytes, as: UTF8.self)
                } else {
                    numeric = host
                }

                return ResolvedAddress(
                    family: info.ai_family,
                    length: info.ai_addrlen,
                    storage: storage,
                    numericHost: numeric
                )
            }
            node = current.pointee.ai_next
        }
        throw HostValidationError.unresolvable(host)
    }
}
