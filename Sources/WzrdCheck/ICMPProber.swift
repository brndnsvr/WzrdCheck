import Darwin
import Foundation
import os
import WzrdCheckCore

enum ProbeOutcome: Sendable, Equatable {
    case reply(rtt: Duration)
    case timedOut
}

/// One-shot unprivileged ICMP echo probe (SimplePing-style SOCK_DGRAM, no
/// root, sandbox-friendly). Sends a single echo request and waits up to
/// `timeout` for a reply matching identifier + sequence; everything else
/// read from the socket is discarded.
enum ICMPProber {

    static func probe(
        address: ResolvedAddress,
        identifier: UInt16,
        sequence: UInt16,
        timeout: Duration
    ) async -> ProbeOutcome {
        let session = ProbeSession()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                session.begin(
                    address: address,
                    identifier: identifier,
                    sequence: sequence,
                    timeout: timeout,
                    continuation: continuation
                )
            }
        } onCancel: {
            session.cancel()
        }
    }
}

/// All mutable state is confined to the private serial queue; the class is
/// only touched from that queue after `begin`/`cancel` hop onto it.
private final class ProbeSession: @unchecked Sendable {

    private static let logger = Logger(
        subsystem: "com.brndnsvr.WzrdCheck", category: "icmp"
    )

    private let queue = DispatchQueue(label: "com.brndnsvr.WzrdCheck.icmp.probe")
    private var finished = false
    private var fd: Int32 = -1
    private var readSource: (any DispatchSourceRead)?
    private var timerSource: (any DispatchSourceTimer)?
    private var continuation: CheckedContinuation<ProbeOutcome, Never>?

    func begin(
        address: ResolvedAddress,
        identifier: UInt16,
        sequence: UInt16,
        timeout: Duration,
        continuation: CheckedContinuation<ProbeOutcome, Never>
    ) {
        queue.async {
            self.start(
                address: address,
                identifier: identifier,
                sequence: sequence,
                timeout: timeout,
                continuation: continuation
            )
        }
    }

    func cancel() {
        queue.async { self.finish(.timedOut) }
    }

    private func start(
        address: ResolvedAddress,
        identifier: UInt16,
        sequence: UInt16,
        timeout: Duration,
        continuation: CheckedContinuation<ProbeOutcome, Never>
    ) {
        // If cancel() won the race onto the queue (a task cancelled before —
        // or while — the probe was being set up), the session is already
        // finished with no continuation stored. Resume immediately and do not
        // open a socket, or the continuation would hang forever and the fd
        // would leak.
        guard !finished else {
            continuation.resume(returning: .timedOut)
            return
        }
        self.continuation = continuation

        let proto: Int32 = address.family == AF_INET6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP
        fd = socket(address.family, SOCK_DGRAM, proto)
        guard fd >= 0 else {
            Self.logger.error("socket() failed: \(String(cString: strerror(errno)))")
            finish(.timedOut)
            return
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)

        let family = address.packetFamily
        let packet = ICMPPacket.echoRequest(
            family: family, identifier: identifier, sequence: sequence
        )
        let sendTime = ContinuousClock.now

        var destination = address.storage
        let sent = packet.withUnsafeBufferPointer { bytes in
            withUnsafePointer(to: &destination) { storagePointer in
                storagePointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, bytes.baseAddress, bytes.count, 0, sa, address.length)
                }
            }
        }
        guard sent == packet.count else {
            // EHOSTUNREACH / ENETUNREACH / sandbox denial: the probe simply
            // never gets a reply. Surface it as a timeout after logging.
            Self.logger.info("sendto(\(address.numericHost)) failed: \(String(cString: strerror(errno)))")
            finish(.timedOut)
            return
        }

        let socketFD = fd
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        read.setEventHandler { [weak self] in
            self?.drainSocket(family: family, identifier: identifier,
                              sequence: sequence, sendTime: sendTime)
        }
        read.setCancelHandler {
            close(socketFD)
        }
        readSource = read
        read.resume()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .nanoseconds(timeout.wholeNanoseconds))
        timer.setEventHandler { [weak self] in
            self?.finish(.timedOut)
        }
        timerSource = timer
        timer.resume()
    }

    private func drainSocket(
        family: ICMPPacket.Family,
        identifier: UInt16,
        sequence: UInt16,
        sendTime: ContinuousClock.Instant
    ) {
        guard !finished else { return }
        var buffer = [UInt8](repeating: 0, count: 65_535)
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { return } // drained (EWOULDBLOCK) or error
            let datagram = Array(buffer[0..<count])
            if ICMPPacket.isMatchingEchoReply(
                datagram, family: family, identifier: identifier, sequence: sequence
            ) {
                finish(.reply(rtt: sendTime.duration(to: .now)))
                return
            }
            // Stale rung, foreign traffic, or a looped-back request: discard.
        }
    }

    private func finish(_ outcome: ProbeOutcome) {
        guard !finished else { return }
        finished = true
        timerSource?.cancel()
        if let readSource {
            readSource.cancel() // cancel handler closes the socket
        } else if fd >= 0 {
            close(fd)
        }
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}
