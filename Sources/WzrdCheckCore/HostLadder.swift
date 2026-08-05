/// The per-host probe ladder state machine.
///
/// This is a pure, synchronous state machine: it owns no clocks, sockets, or
/// timers. The runtime feeds it events (`started`, `replyReceived`, `timedOut`,
/// `wokeFromSleep`, `hourlyTimerFired`) and executes the commands it returns
/// (send a probe with a given reply timeout, enter healthy sleep, wait for the
/// next hourly probe, post a transition notification).
///
/// Ladder rules:
/// - Ten rungs; each rung's value is the ICMP echo *reply timeout*:
///   1, 2, 3, 4, 5, 10, 20, 30, 40, 60 seconds.
/// - A reply on any rung resets to rung 1 immediately.
/// - A timeout advances to the next rung; a timeout on rung 10 marks the host
///   DOWN (175 s from first probe to DOWN with no replies).
/// - DOWN hosts are never abandoned: one probe per hour, forever.
/// - Two consecutive replies make the host UP/healthy: stop probing and sleep
///   for a configurable interval, then re-enter the ladder at rung 1.
/// - The consecutive-reply counter resets on any timeout and on wake from
///   sleep, so trust must be re-earned with two fresh replies each cycle.
/// - A reply to the hourly probe counts as the first of the two consecutive
///   replies required to clear DOWN.
public struct HostLadder: Sendable, Equatable {

    /// Echo reply timeouts for rungs 1...10.
    public static let rungTimeouts: [Duration] = [
        .seconds(1), .seconds(2), .seconds(3), .seconds(4), .seconds(5),
        .seconds(10), .seconds(20), .seconds(30), .seconds(40), .seconds(60),
    ]

    public static var rungCount: Int { rungTimeouts.count }

    /// Reply timeout for the single hourly probe while DOWN.
    public static let hourlyProbeTimeout: Duration = .seconds(5)

    /// Interval between probes while DOWN.
    public static let hourlyInterval: Duration = .seconds(3600)

    /// Consecutive replies required before the host is trusted as UP.
    public static let repliesToTrust = 2

    /// The host's last *determined* availability. `unknown` until the first
    /// full descent or first trusted pair of replies completes.
    public enum Availability: Sendable, Equatable {
        case unknown
        case up
        case down
    }

    /// What the machine is currently doing.
    public enum Mode: Sendable, Equatable {
        /// Freshly created; nothing scheduled until `.started`.
        case idle
        /// A ladder probe is outstanding on the given 1-based rung.
        case probing(rung: Int)
        /// A single hourly probe is outstanding while the host is DOWN.
        case probingHourly
        /// Healthy sleep after two consecutive replies.
        case sleeping
        /// DOWN; waiting for the next hourly probe slot.
        case waitingHourly
    }

    public enum Event: Sendable, Equatable {
        case started
        case replyReceived
        case timedOut
        case wokeFromSleep
        case hourlyTimerFired
    }

    public enum Command: Sendable, Equatable {
        /// Send one echo request and wait up to `timeout` for the reply.
        case sendProbe(timeout: Duration)
        /// Two consecutive replies: stop probing for the user's sleep interval.
        case enterSleep
        /// DOWN: wait this long before the next hourly probe.
        case waitHourly(Duration)
        /// Transitioned into DOWN — from up, or from unknown (a freshly added
        /// host that turns out to be dead is worth an alert too; deliberate
        /// extension of the "UP -> DOWN only" rule, deduplicated while down).
        case notifyDown
        /// Transitioned DOWN -> UP (two consecutive replies after being down).
        case notifyRecovered
    }

    public private(set) var mode: Mode = .idle
    public private(set) var availability: Availability = .unknown
    public private(set) var consecutiveReplies = 0

    /// The rung of the currently outstanding ladder probe, if any.
    public var currentRung: Int? {
        if case .probing(let rung) = mode { return rung }
        return nil
    }

    public init() {}

    public mutating func handle(_ event: Event) -> [Command] {
        switch (mode, event) {

        case (.idle, .started), (.sleeping, .wokeFromSleep):
            // Trust is re-earned from scratch each cycle.
            consecutiveReplies = 0
            return probe(rung: 1)

        case (.probing, .replyReceived):
            consecutiveReplies += 1
            if consecutiveReplies >= Self.repliesToTrust {
                let wasDown = availability == .down
                availability = .up
                mode = .sleeping
                return wasDown ? [.notifyRecovered, .enterSleep] : [.enterSleep]
            }
            // One reply is not yet trust: back to rung 1 immediately.
            return probe(rung: 1)

        case (.probing(let rung), .timedOut):
            consecutiveReplies = 0
            if rung < Self.rungCount {
                return probe(rung: rung + 1)
            }
            // Timeout on the final rung: the host is DOWN.
            let wasDown = availability == .down
            availability = .down
            mode = .waitingHourly
            return wasDown
                ? [.waitHourly(Self.hourlyInterval)]
                : [.notifyDown, .waitHourly(Self.hourlyInterval)]

        case (.waitingHourly, .hourlyTimerFired):
            mode = .probingHourly
            return [.sendProbe(timeout: Self.hourlyProbeTimeout)]

        case (.probingHourly, .replyReceived):
            // The hourly reply is the first of the two consecutive replies
            // required before declaring the host UP again.
            consecutiveReplies = 1
            return probe(rung: 1)

        case (.probingHourly, .timedOut):
            consecutiveReplies = 0
            mode = .waitingHourly
            return [.waitHourly(Self.hourlyInterval)]

        default:
            // Stale or out-of-order event (e.g. a timeout that raced a reply
            // the machine already consumed). Ignore; state is unchanged.
            return []
        }
    }

    private mutating func probe(rung: Int) -> [Command] {
        mode = .probing(rung: rung)
        return [.sendProbe(timeout: Self.rungTimeouts[rung - 1])]
    }
}
