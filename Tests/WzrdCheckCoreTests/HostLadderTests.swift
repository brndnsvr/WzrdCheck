import Testing
import WzrdCheckCore

@Suite("Probe ladder state machine")
struct HostLadderTests {

    // MARK: - Helpers

    /// Starts a fresh machine and returns it with the rung-1 probe outstanding.
    private func startedMachine() -> HostLadder {
        var machine = HostLadder()
        let commands = machine.handle(.started)
        #expect(commands == [.sendProbe(timeout: HostLadder.probeTimeout)])
        return machine
    }

    /// The command batch expected when a timeout advances the walkout to
    /// `rung`: the rung's gap then the probe — with the zero gap elided.
    private func advance(toRung rung: Int) -> [HostLadder.Command] {
        let gap = HostLadder.rungGaps[rung - 2]
        let send = HostLadder.Command.sendProbe(timeout: HostLadder.probeTimeout)
        return gap == .zero ? [send] : [.waitBeforeProbe(gap), send]
    }

    /// Drives a started machine all the way down the ladder (9 timeouts).
    /// Returns the commands from the final, DOWN-marking timeout.
    @discardableResult
    private func descendToDown(_ machine: inout HostLadder) -> [HostLadder.Command] {
        var last: [HostLadder.Command] = []
        for _ in 1...HostLadder.rungCount {
            last = machine.handle(.timedOut)
        }
        return last
    }

    // MARK: - Ladder shape

    @Test("Fixed 5s probe timeout; gaps 0,5,10,25 then 55s")
    func rungTable() {
        #expect(HostLadder.probeTimeout == .seconds(5))
        let expected: [Duration] = [
            .zero, .seconds(5), .seconds(10), .seconds(25),
            .seconds(55), .seconds(55), .seconds(55), .seconds(55),
        ]
        #expect(HostLadder.rungGaps == expected)
        #expect(HostLadder.rungCount == 9)
    }

    @Test("Time to DOWN is 5m 05s: nine 5s timeouts plus all gaps")
    func timeToDownIdentity() {
        let gaps = HostLadder.rungGaps.reduce(Duration.zero, +)
        let timeouts = HostLadder.probeTimeout * HostLadder.rungCount
        #expect(timeouts + gaps == .seconds(305))
    }

    @Test("Recovery is re-probed within 60s mid-walkout, 65s at the tail")
    func walkoutCadenceBound() {
        for gap in HostLadder.rungGaps {
            #expect(gap + HostLadder.probeTimeout <= .seconds(60))
        }
        // Tail worst case: a host returning during the final rung's reply
        // window waits for the first recheck instead of a rung gap.
        #expect(HostLadder.recheckDelays[0] + HostLadder.probeTimeout == .seconds(65))
    }

    @Test("Recheck delays are 1, 2, then 5 minutes")
    func recheckTable() {
        let expected: [Duration] = [.seconds(60), .seconds(120), .seconds(300)]
        #expect(HostLadder.recheckDelays == expected)
    }

    // MARK: - Full descent

    @Test("Full descent: 9 timeouts walk every rung then mark DOWN once")
    func fullDescentToDown() {
        var machine = startedMachine()

        // Timeouts 1...8 advance through rungs 2...9 with the right gaps.
        for rung in 2...HostLadder.rungCount {
            let commands = machine.handle(.timedOut)
            #expect(commands == advance(toRung: rung))
            #expect(machine.mode == .probing(rung: rung))
            #expect(machine.availability == .unknown)
            #expect(machine.consecutiveReplies == 0)
        }

        // The 9th timeout (on rung 9) marks the host DOWN.
        let final = machine.handle(.timedOut)
        #expect(final == [.notifyDown, .waitRecheck(.seconds(60))])
        #expect(machine.mode == .waitingRecheck)
        #expect(machine.availability == .down)
    }

    // MARK: - Reset on reply

    @Test("A reply on any rung resets to rung 1 immediately", arguments: 1...9)
    func resetOnReply(fromRung rung: Int) {
        var machine = startedMachine()
        for _ in 1..<rung {
            _ = machine.handle(.timedOut)
        }
        #expect(machine.mode == .probing(rung: rung))

        let commands = machine.handle(.replyReceived)
        #expect(commands == [.sendProbe(timeout: HostLadder.probeTimeout)])
        #expect(machine.mode == .probing(rung: 1))
        #expect(machine.consecutiveReplies == 1)
        // One reply is never enough to change availability.
        #expect(machine.availability == .unknown)
    }

    // MARK: - Two-reply trust

    @Test("Two consecutive replies enter healthy sleep")
    func twoReplySleepEntry() {
        var machine = startedMachine()

        _ = machine.handle(.replyReceived)
        let commands = machine.handle(.replyReceived)

        #expect(commands == [.enterSleep])
        #expect(machine.mode == .sleeping)
        #expect(machine.availability == .up)
        #expect(machine.consecutiveReplies == 2)
    }

    @Test("First UP from unknown does not notify")
    func firstUpIsSilent() {
        var machine = startedMachine()
        _ = machine.handle(.replyReceived)
        let commands = machine.handle(.replyReceived)
        #expect(!commands.contains(.notifyRecovered))
        #expect(!commands.contains(.notifyDown))
    }

    @Test("A timeout resets the consecutive-reply counter")
    func timeoutResetsCounter() {
        var machine = startedMachine()

        _ = machine.handle(.replyReceived)            // 1 reply banked
        #expect(machine.consecutiveReplies == 1)

        let afterTimeout = machine.handle(.timedOut)  // counter wiped, rung 2
        #expect(machine.consecutiveReplies == 0)
        #expect(afterTimeout == advance(toRung: 2))
        #expect(machine.mode == .probing(rung: 2))

        // Trust must now be earned with two fresh replies.
        _ = machine.handle(.replyReceived)
        #expect(machine.mode == .probing(rung: 1))
        let commands = machine.handle(.replyReceived)
        #expect(commands == [.enterSleep])
        #expect(machine.availability == .up)
    }

    // MARK: - Wake behavior

    @Test("Waking from sleep resets the counter and probes rung 1")
    func wakeBehavior() {
        var machine = startedMachine()
        _ = machine.handle(.replyReceived)
        _ = machine.handle(.replyReceived)
        #expect(machine.mode == .sleeping)

        let commands = machine.handle(.wokeFromSleep)
        #expect(commands == [.sendProbe(timeout: HostLadder.probeTimeout)])
        #expect(machine.mode == .probing(rung: 1))
        #expect(machine.consecutiveReplies == 0)
        // Still considered up while it re-earns trust.
        #expect(machine.availability == .up)

        // Two fresh replies are required to sleep again.
        _ = machine.handle(.replyReceived)
        #expect(machine.mode == .probing(rung: 1))
        let second = machine.handle(.replyReceived)
        #expect(second == [.enterSleep])
        #expect(machine.mode == .sleeping)
    }

    @Test("An up host that dies descends the full ladder and notifies once")
    func upHostDies() {
        var machine = startedMachine()
        _ = machine.handle(.replyReceived)
        _ = machine.handle(.replyReceived)
        _ = machine.handle(.wokeFromSleep)

        let final = descendToDown(&machine)
        #expect(final == [.notifyDown, .waitRecheck(.seconds(60))])
        #expect(machine.availability == .down)
    }

    // MARK: - DOWN / recheck behavior

    @Test("DOWN host rechecks at 1, 2, then every 5 minutes, silently")
    func recheckEscalation() {
        var machine = startedMachine()
        descendToDown(&machine)
        #expect(machine.mode == .waitingRecheck)

        // Each failed recheck escalates the delay; the cap repeats forever.
        let delays: [Duration] = [
            .seconds(120), .seconds(300), .seconds(300), .seconds(300),
        ]
        for delay in delays {
            let probeCommands = machine.handle(.recheckTimerFired)
            #expect(probeCommands == [.sendProbe(timeout: HostLadder.probeTimeout)])
            #expect(machine.mode == .probingRecheck(manual: false))

            let afterTimeout = machine.handle(.timedOut)
            #expect(afterTimeout == [.waitRecheck(delay)])
            #expect(machine.mode == .waitingRecheck)
            #expect(machine.availability == .down)
            #expect(!afterTimeout.contains(.notifyDown))
        }
    }

    @Test("Re-entering DOWN restarts the recheck ladder at 1 minute")
    func recheckLadderResetsOnNewDown() {
        var machine = startedMachine()
        descendToDown(&machine)

        // Escalate to the 5-minute cap.
        for _ in 1...3 {
            _ = machine.handle(.recheckTimerFired)
            _ = machine.handle(.timedOut)
        }

        // Recover fully, then die again.
        _ = machine.handle(.recheckTimerFired)
        _ = machine.handle(.replyReceived)
        _ = machine.handle(.replyReceived)
        #expect(machine.mode == .sleeping)
        #expect(machine.availability == .up)

        _ = machine.handle(.wokeFromSleep)
        let entry = descendToDown(&machine)
        #expect(entry == [.notifyDown, .waitRecheck(.seconds(60))])
        #expect(machine.recheckIndex == 0)

        // Escalation restarts from the bottom of the ladder: the first
        // failed recheck of the new outage waits 2 minutes, not the cap.
        _ = machine.handle(.recheckTimerFired)
        let afterFirstMiss = machine.handle(.timedOut)
        #expect(afterFirstMiss == [.waitRecheck(.seconds(120))])
    }

    // MARK: - Manual retry

    @Test("Manual retry fires the recheck probe immediately")
    func manualRetryFiresRecheck() {
        var machine = startedMachine()
        descendToDown(&machine)

        let commands = machine.handle(.retryRequested)
        #expect(commands == [.sendProbe(timeout: HostLadder.probeTimeout)])
        #expect(machine.mode == .probingRecheck(manual: true))
    }

    @Test("A failed manual retry does not consume the recheck ladder")
    func manualRetryTimeoutKeepsCadence() {
        var machine = startedMachine()
        descendToDown(&machine)

        // Two impatient clicks, both timing out: the current 1-minute delay
        // restarts each time instead of escalating toward the 5-minute cap.
        for _ in 1...2 {
            _ = machine.handle(.retryRequested)
            let afterTimeout = machine.handle(.timedOut)
            #expect(afterTimeout == [.waitRecheck(.seconds(60))])
            #expect(machine.recheckIndex == 0)
            #expect(machine.availability == .down)
        }

        // The automatic cadence then escalates from where it left off.
        _ = machine.handle(.recheckTimerFired)
        let auto = machine.handle(.timedOut)
        #expect(auto == [.waitRecheck(.seconds(120))])
        #expect(machine.recheckIndex == 1)
    }

    @Test("A reply to a manual retry counts as the first trust reply")
    func manualRetryReplyRecovers() {
        var machine = startedMachine()
        descendToDown(&machine)

        _ = machine.handle(.retryRequested)
        _ = machine.handle(.replyReceived)
        #expect(machine.consecutiveReplies == 1)
        #expect(machine.availability == .down)

        let recovered = machine.handle(.replyReceived)
        #expect(recovered == [.notifyRecovered, .enterSleep])
        #expect(machine.availability == .up)
    }

    @Test("DOWN -> UP requires two consecutive replies")
    func downToUpNeedsTwoReplies() {
        var machine = startedMachine()
        descendToDown(&machine)

        _ = machine.handle(.recheckTimerFired)

        // Recheck reply: re-enter ladder at rung 1; counts as reply #1.
        let afterRecheckReply = machine.handle(.replyReceived)
        #expect(afterRecheckReply == [.sendProbe(timeout: HostLadder.probeTimeout)])
        #expect(machine.mode == .probing(rung: 1))
        #expect(machine.consecutiveReplies == 1)
        // One reply is NOT enough to clear DOWN.
        #expect(machine.availability == .down)

        // Second consecutive reply: recovered.
        let recovered = machine.handle(.replyReceived)
        #expect(recovered == [.notifyRecovered, .enterSleep])
        #expect(machine.availability == .up)
        #expect(machine.mode == .sleeping)
    }

    @Test("Recheck reply followed by a timeout does not recover, and re-descending stays silent")
    func recheckReplyThenTimeoutStaysDown() {
        var machine = startedMachine()
        descendToDown(&machine)

        _ = machine.handle(.recheckTimerFired)
        _ = machine.handle(.replyReceived)             // rung 1 re-entered, counter 1
        let afterTimeout = machine.handle(.timedOut)   // trust wiped

        #expect(machine.consecutiveReplies == 0)
        #expect(machine.availability == .down)
        #expect(afterTimeout == advance(toRung: 2))
        #expect(machine.mode == .probing(rung: 2))

        // Full re-descent ends DOWN again with no duplicate notification.
        var last: [HostLadder.Command] = afterTimeout
        for _ in 2...HostLadder.rungCount {
            last = machine.handle(.timedOut)
        }
        #expect(last == [.waitRecheck(.seconds(60))])
        #expect(!last.contains(.notifyDown))
        #expect(machine.availability == .down)
    }

    // MARK: - Robustness

    @Test("Stale events in non-matching modes are ignored")
    func staleEventsIgnored() {
        var machine = startedMachine()
        _ = machine.handle(.replyReceived)
        _ = machine.handle(.replyReceived)
        #expect(machine.mode == .sleeping)

        let before = machine
        #expect(machine.handle(.timedOut).isEmpty)
        #expect(machine.handle(.replyReceived).isEmpty)
        #expect(machine.handle(.recheckTimerFired).isEmpty)
        #expect(machine.handle(.retryRequested).isEmpty)
        #expect(machine.handle(.started).isEmpty)
        #expect(machine == before)
    }

    @Test("Recheck events outside waitingRecheck are ignored")
    func recheckTimerIgnoredElsewhere() {
        var idle = HostLadder()
        #expect(idle.handle(.recheckTimerFired).isEmpty)
        #expect(idle.handle(.retryRequested).isEmpty)
        #expect(idle.mode == .idle)

        var probing = startedMachine()
        let before = probing
        #expect(probing.handle(.recheckTimerFired).isEmpty)
        #expect(probing.handle(.retryRequested).isEmpty)
        #expect(probing == before)
    }

    @Test("Idle machine only responds to started")
    func idleIgnoresEverythingButStart() {
        var machine = HostLadder()
        #expect(machine.handle(.replyReceived).isEmpty)
        #expect(machine.handle(.timedOut).isEmpty)
        #expect(machine.handle(.wokeFromSleep).isEmpty)
        #expect(machine.mode == .idle)
    }
}
