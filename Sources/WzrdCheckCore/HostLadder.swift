/// The per-host probe ladder state machine.
///
/// This is a pure, synchronous state machine: it owns no clocks, sockets, or
/// timers. The runtime feeds it events (`started`, `replyReceived`, `timedOut`,
/// `wokeFromSleep`, `recheckTimerFired`) and executes the commands it returns
/// (wait, send a probe, enter healthy sleep, wait for the next recheck, post a
/// transition notification).
///
/// Ladder rules:
/// - Every probe uses the same 5 s echo reply timeout — an unanswered echo
///   request is never answered late, so longer windows are dead air. The
///   walkout cadence lives in the gap scheduled after each timeout instead.
/// - Nine rungs. Gaps after a miss: 0, 5, 10, 25, then 55 s — probes go out
///   at 0:00, 0:05, 0:15, 0:30, 1:00, then once a minute.
/// - A reply on any rung resets to rung 1 immediately.
/// - A timeout advances to the next rung; a timeout on rung 9 marks the host
///   DOWN (5 m 05 s from first probe to DOWN with no replies).
/// - DOWN hosts are never abandoned: rechecked after 1 min, then 2 min, then
///   every 5 min, forever. Each fresh DOWN restarts the recheck ladder at
///   1 min, so a reboot that finished just as DOWN was declared is caught fast.
/// - A manual retry (`retryRequested`) fires the recheck immediately; if it
///   times out, the recheck ladder is NOT advanced — the current delay simply
///   restarts, so impatient clicking can never slow the automatic cadence.
/// - Two consecutive replies make the host UP/healthy: stop probing and sleep
///   for a configurable interval, then re-enter the ladder at rung 1.
/// - The consecutive-reply counter resets on any timeout and on wake from
///   sleep, so trust must be re-earned with two fresh replies each cycle.
/// - A reply to a recheck probe counts as the first of the two consecutive
///   replies required to clear DOWN.
public struct HostLadder: Sendable, Equatable {

    /// Echo reply timeout for every probe. Generous against any real RTT;
    /// cadence is carried by `rungGaps`, not by stretching this.
    public static let probeTimeout: Duration = .seconds(5)

    /// Gap between a timeout on rung k and the probe on rung k+1
    /// (index k-1). Fast head to absorb blips, then a 1-minute cadence so a
    /// host that comes back mid-walkout is re-probed within 60 s (returning
    /// during the final rung's reply window is caught by the first 1-minute
    /// recheck instead — ~65 s worst case).
    public static let rungGaps: [Duration] = [
        .zero, .seconds(5), .seconds(10), .seconds(25),
        .seconds(55), .seconds(55), .seconds(55), .seconds(55),
    ]

    public static var rungCount: Int { rungGaps.count + 1 }

    /// Delays before successive recheck probes while DOWN; the last entry
    /// repeats forever.
    public static let recheckDelays: [Duration] = [
        .seconds(60), .seconds(120), .seconds(300),
    ]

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
        /// A ladder probe is outstanding on the given 1-based rung — or, on
        /// rungs 2+, the pre-probe gap is still being waited out. The runtime
        /// executes each command batch sequentially, so the two phases can
        /// never race.
        case probing(rung: Int)
        /// A single recheck probe is outstanding while the host is DOWN.
        /// `manual` remembers whether the user requested it, because a
        /// timed-out manual recheck must not advance the recheck ladder.
        case probingRecheck(manual: Bool)
        /// Healthy sleep after two consecutive replies.
        case sleeping
        /// DOWN; waiting for the next recheck slot.
        case waitingRecheck
    }

    public enum Event: Sendable, Equatable {
        case started
        case replyReceived
        case timedOut
        case wokeFromSleep
        case recheckTimerFired
        /// The user asked for an immediate recheck while DOWN (the runtime
        /// cut the recheck wait short). Ignored in every other mode.
        case retryRequested
    }

    public enum Command: Sendable, Equatable {
        /// Wait this long before executing the next command in the batch
        /// (the gap that paces the walkout).
        case waitBeforeProbe(Duration)
        /// Send one echo request and wait up to `timeout` for the reply.
        case sendProbe(timeout: Duration)
        /// Two consecutive replies: stop probing for the user's sleep interval.
        case enterSleep
        /// DOWN: wait this long before the next recheck probe.
        case waitRecheck(Duration)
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

    /// Position on the recheck ladder while DOWN: index into `recheckDelays`,
    /// clamped at the last entry.
    public private(set) var recheckIndex = 0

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
                return probe(rung: rung + 1, after: Self.rungGaps[rung - 1])
            }
            // Timeout on the final rung: the host is DOWN. Every fresh DOWN
            // starts the recheck ladder over at its shortest delay.
            let wasDown = availability == .down
            availability = .down
            mode = .waitingRecheck
            recheckIndex = 0
            let wait = Command.waitRecheck(Self.recheckDelays[0])
            return wasDown ? [wait] : [.notifyDown, wait]

        case (.waitingRecheck, .recheckTimerFired), (.waitingRecheck, .retryRequested):
            mode = .probingRecheck(manual: event == .retryRequested)
            return [.sendProbe(timeout: Self.probeTimeout)]

        case (.probingRecheck, .replyReceived):
            // The recheck reply is the first of the two consecutive replies
            // required before declaring the host UP again.
            consecutiveReplies = 1
            return probe(rung: 1)

        case (.probingRecheck(let manual), .timedOut):
            consecutiveReplies = 0
            if !manual {
                recheckIndex = min(recheckIndex + 1, Self.recheckDelays.count - 1)
            }
            mode = .waitingRecheck
            return [.waitRecheck(Self.recheckDelays[recheckIndex])]

        default:
            // Stale or out-of-order event (e.g. a timeout that raced a reply
            // the machine already consumed). Ignore; state is unchanged.
            return []
        }
    }

    private mutating func probe(rung: Int, after gap: Duration = .zero) -> [Command] {
        mode = .probing(rung: rung)
        let send = Command.sendProbe(timeout: Self.probeTimeout)
        return gap == .zero ? [send] : [.waitBeforeProbe(gap), send]
    }
}
