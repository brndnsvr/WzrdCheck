import Testing
import WzrdCheckCore

@Suite("Probe ladder state machine")
struct HostLadderTests {

    // MARK: - Helpers

    /// Starts a fresh machine and returns it with the rung-1 probe outstanding.
    private func startedMachine() -> HostLadder {
        var machine = HostLadder()
        let commands = machine.handle(.started)
        #expect(commands == [.sendProbe(timeout: .seconds(1))])
        return machine
    }

    /// Drives a started machine all the way down the ladder (10 timeouts).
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

    @Test("Rung timeouts are 1,2,3,4,5,10,20,30,40,60 and total 175s")
    func rungTable() {
        let expected: [Duration] = [
            .seconds(1), .seconds(2), .seconds(3), .seconds(4), .seconds(5),
            .seconds(10), .seconds(20), .seconds(30), .seconds(40), .seconds(60),
        ]
        #expect(HostLadder.rungTimeouts == expected)
        let total = HostLadder.rungTimeouts.reduce(Duration.zero, +)
        #expect(total == .seconds(175))
    }

    // MARK: - Full descent

    @Test("Full descent: 10 timeouts walk every rung then mark DOWN once")
    func fullDescentToDown() {
        var machine = startedMachine()

        // Timeouts 1...9 advance through rungs 2...10 with the right reply timeouts.
        for rung in 2...HostLadder.rungCount {
            let commands = machine.handle(.timedOut)
            #expect(commands == [.sendProbe(timeout: HostLadder.rungTimeouts[rung - 1])])
            #expect(machine.mode == .probing(rung: rung))
            #expect(machine.availability == .unknown)
            #expect(machine.consecutiveReplies == 0)
        }

        // The 10th timeout (on rung 10) marks the host DOWN.
        let final = machine.handle(.timedOut)
        #expect(final == [.notifyDown, .waitHourly(HostLadder.hourlyInterval)])
        #expect(machine.mode == .waitingHourly)
        #expect(machine.availability == .down)
    }

    // MARK: - Reset on reply

    @Test("A reply on any rung resets to rung 1 immediately", arguments: 1...10)
    func resetOnReply(fromRung rung: Int) {
        var machine = startedMachine()
        for _ in 1..<rung {
            _ = machine.handle(.timedOut)
        }
        #expect(machine.mode == .probing(rung: rung))

        let commands = machine.handle(.replyReceived)
        #expect(commands == [.sendProbe(timeout: .seconds(1))])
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
        #expect(afterTimeout == [.sendProbe(timeout: .seconds(2))])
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
        #expect(commands == [.sendProbe(timeout: .seconds(1))])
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
        #expect(final == [.notifyDown, .waitHourly(HostLadder.hourlyInterval)])
        #expect(machine.availability == .down)
    }

    // MARK: - DOWN / hourly behavior

    @Test("DOWN host re-probes hourly and stays DOWN on timeout, silently")
    func hourlyReprobeAfterDown() {
        var machine = startedMachine()
        descendToDown(&machine)
        #expect(machine.mode == .waitingHourly)

        let probeCommands = machine.handle(.hourlyTimerFired)
        #expect(probeCommands == [.sendProbe(timeout: HostLadder.hourlyProbeTimeout)])
        #expect(machine.mode == .probingHourly)

        // Hourly timeout: still down, no new notification, wait another hour.
        let afterTimeout = machine.handle(.timedOut)
        #expect(afterTimeout == [.waitHourly(HostLadder.hourlyInterval)])
        #expect(machine.mode == .waitingHourly)
        #expect(machine.availability == .down)

        // And again, indefinitely.
        _ = machine.handle(.hourlyTimerFired)
        let again = machine.handle(.timedOut)
        #expect(again == [.waitHourly(HostLadder.hourlyInterval)])
        #expect(machine.availability == .down)
    }

    @Test("DOWN -> UP requires two consecutive replies")
    func downToUpNeedsTwoReplies() {
        var machine = startedMachine()
        descendToDown(&machine)

        _ = machine.handle(.hourlyTimerFired)

        // Hourly reply: re-enter ladder at rung 1; counts as reply #1.
        let afterHourlyReply = machine.handle(.replyReceived)
        #expect(afterHourlyReply == [.sendProbe(timeout: .seconds(1))])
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

    @Test("Hourly reply followed by a timeout does not recover, and re-descending stays silent")
    func hourlyReplyThenTimeoutStaysDown() {
        var machine = startedMachine()
        descendToDown(&machine)

        _ = machine.handle(.hourlyTimerFired)
        _ = machine.handle(.replyReceived)             // rung 1 re-entered, counter 1
        let afterTimeout = machine.handle(.timedOut)   // trust wiped

        #expect(machine.consecutiveReplies == 0)
        #expect(machine.availability == .down)
        #expect(afterTimeout == [.sendProbe(timeout: .seconds(2))])
        #expect(machine.mode == .probing(rung: 2))

        // Full re-descent ends DOWN again with no duplicate notification.
        var last: [HostLadder.Command] = afterTimeout
        for _ in 2...HostLadder.rungCount {
            last = machine.handle(.timedOut)
        }
        #expect(last == [.waitHourly(HostLadder.hourlyInterval)])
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
        #expect(machine.handle(.hourlyTimerFired).isEmpty)
        #expect(machine.handle(.started).isEmpty)
        #expect(machine == before)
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
