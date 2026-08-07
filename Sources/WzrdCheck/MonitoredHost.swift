import Foundation
import Observation
import os
import WzrdCheckCore

/// Debug-only time compression: set WZRDCHECK_TIME_SCALE=60 in the
/// environment to make every ladder gap, sleep, and recheck wait run
/// 60x faster. Used to verify notification transitions without waiting
/// 305 real seconds for a full descent. Defaults to 1 (real time).
enum TimeScale {
    static let factor: Double = {
        guard let raw = ProcessInfo.processInfo.environment["WZRDCHECK_TIME_SCALE"],
              let value = Double(raw), value >= 1
        else { return 1 }
        return value
    }()

    static func scaled(_ duration: Duration) -> Duration {
        factor == 1 ? duration : duration / factor
    }
}

enum HostDisplayState {
    case up, checking, down, sleeping
}

/// Runtime driver for one monitored host: owns the ladder state machine,
/// executes its commands (wait / probe / sleep / recheck / notify), and
/// exposes observable status for the UI. Each host is independently
/// scheduled — there is no global tick.
@MainActor
@Observable
final class MonitoredHost: Identifiable {

    private nonisolated static let logger = Logger(
        subsystem: "com.brndnsvr.WzrdCheck", category: "monitor"
    )

    let config: HostConfig
    nonisolated var id: UUID { config.id }

    private(set) var machine = HostLadder()
    private(set) var lastReplyAt: Date?
    private(set) var lastRTT: Duration?
    private(set) var downSince: Date?
    private(set) var sleepUntil: Date?
    private(set) var nextProbeAt: Date?
    private(set) var nextRecheckAt: Date?
    private(set) var resolvedNumericHost: String?

    /// Stable per-host ICMP identifier; sequence increments per probe so
    /// replies from earlier rungs can never satisfy the current probe.
    private let identifier = UInt16.random(in: 1...UInt16.max)
    private var sequence: UInt16 = 0
    private var cachedAddress: ResolvedAddress?
    private var task: Task<Void, Never>?

    /// Resumes the currently pending wait, if any (see interruptibleSleep).
    private var waitContinuation: CheckedContinuation<Void, Never>?
    /// Ties each timer to the wait it belongs to, so a timer outliving a
    /// manually cut-short wait can never resume a later one.
    private var waitGeneration = 0
    /// Set by retryNow() before resuming, so interruptibleSleep can report
    /// that the wait was cut short rather than elapsed.
    private var waitWasCutShort = false

    var notifier: Notifier?
    var sleepIntervalProvider: @MainActor () -> Duration = { .seconds(300) }

    init(config: HostConfig) {
        self.config = config
    }

    func start() {
        guard task == nil else { return }
        task = Task { await run() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        var commands = machine.handle(.started)
        while !Task.isCancelled {
            guard let event = await perform(commands) else { return }
            commands = machine.handle(event)
        }
    }

    /// Executes a command batch and returns the resulting event, or nil when
    /// the host was cancelled (removed / app quitting).
    private func perform(_ commands: [HostLadder.Command]) async -> HostLadder.Event? {
        var nextEvent: HostLadder.Event?
        for command in commands {
            if Task.isCancelled { return nil }
            switch command {
            case .notifyDown:
                downSince = Date()
                notifier?.notifyDown(host: self)

            case .notifyRecovered:
                notifier?.notifyRecovered(host: self)
                downSince = nil

            case .waitBeforeProbe(let gap):
                let wait = TimeScale.scaled(gap)
                nextProbeAt = Date().addingTimeInterval(wait.timeInterval)
                defer { nextProbeAt = nil }
                guard await interruptibleSleep(for: wait) != .cancelled else { return nil }
                cachedAddress = nil // hostnames may move during an outage

            case .sendProbe(let timeout):
                // The scaled reply timeout races real network RTT: floor it
                // at 1 s so TIME_SCALE testing doesn't fail live hosts merely
                // for being more than 83 ms away.
                nextEvent = await probe(timeout: max(TimeScale.scaled(timeout), .seconds(1)))

            case .enterSleep:
                let interval = TimeScale.scaled(sleepIntervalProvider())
                sleepUntil = Date().addingTimeInterval(interval.timeInterval)
                defer { sleepUntil = nil }
                guard await interruptibleSleep(for: interval) != .cancelled else { return nil }
                cachedAddress = nil // hostnames may point elsewhere after a sleep
                nextEvent = .wokeFromSleep

            case .waitRecheck(let delay):
                let wait = TimeScale.scaled(delay)
                nextRecheckAt = Date().addingTimeInterval(wait.timeInterval)
                defer { nextRecheckAt = nil }
                switch await interruptibleSleep(for: wait) {
                case .cancelled:
                    return nil
                case .elapsed:
                    nextEvent = .recheckTimerFired
                case .cutShort:
                    // A timed-out manual recheck must not advance the
                    // recheck ladder, so the machine needs to know.
                    nextEvent = .retryRequested
                }
                cachedAddress = nil
            }
        }
        return nextEvent
    }

    // MARK: - Interruptible waits

    /// True while a wait is pending that retryNow() could cut short (false
    /// while a probe is actually in flight).
    var canRetryNow: Bool { waitContinuation != nil }

    /// Cuts the current wait short so the next probe fires immediately: a
    /// down host's recheck delay, a walkout gap, or a healthy sleep. No-op
    /// when nothing is waiting (e.g. a probe is already in flight).
    func retryNow() {
        guard waitContinuation != nil else { return }
        waitWasCutShort = true
        resumeWait()
    }

    private enum WaitOutcome {
        case elapsed, cutShort, cancelled
    }

    /// Sleeps for `duration` unless cut short by retryNow() or ended by
    /// cancellation (host removed / app quitting).
    private func interruptibleSleep(for duration: Duration) async -> WaitOutcome {
        waitGeneration += 1
        let generation = waitGeneration
        waitWasCutShort = false
        let timer = Task { try? await Task.sleep(for: duration) }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waitContinuation = continuation
                Task { [weak self] in
                    _ = await timer.value
                    self?.finishWait(generation: generation)
                }
            }
        } onCancel: {
            timer.cancel()
        }
        timer.cancel() // stop a timer that outlives a cut-short wait
        if Task.isCancelled { return .cancelled }
        return waitWasCutShort ? .cutShort : .elapsed
    }

    private func finishWait(generation: Int) {
        guard generation == waitGeneration else { return } // stale timer
        resumeWait()
    }

    private func resumeWait() {
        waitContinuation?.resume()
        waitContinuation = nil
    }

    private func probe(timeout: Duration) async -> HostLadder.Event {
        if cachedAddress == nil {
            do {
                let resolved = try await Resolver.resolve(config.address)
                cachedAddress = resolved
                resolvedNumericHost = resolved.numericHost
            } catch {
                // DNS is unavailable or the name vanished: pace exactly like
                // a probe timeout so the ladder cadence is preserved.
                Self.logger.info("Resolution failed for \(self.config.address, privacy: .public); treating as timeout")
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            if Task.isCancelled { return .timedOut }
        }
        guard let address = cachedAddress else { return .timedOut }

        sequence &+= 1
        let outcome = await ICMPProber.probe(
            address: address,
            identifier: identifier,
            sequence: sequence,
            timeout: timeout
        )
        switch outcome {
        case .reply(let rtt):
            lastReplyAt = Date()
            lastRTT = rtt
            return .replyReceived
        case .timedOut:
            return .timedOut
        }
    }
}

// MARK: - Display helpers

extension MonitoredHost {

    var displayState: HostDisplayState {
        switch machine.mode {
        case .sleeping:
            return .sleeping
        case .waitingRecheck, .probingRecheck:
            return .down
        case .probing:
            switch machine.availability {
            case .down: return .down
            case .up: return .up
            case .unknown: return .checking
            }
        case .idle:
            return .checking
        }
    }

    var stateLabel: String {
        switch machine.mode {
        case .sleeping:
            return "Up · sleeping"
        case .waitingRecheck:
            return "Down"
        case .probingRecheck:
            return "Down · probing"
        case .probing(let rung):
            let prefix: String
            switch machine.availability {
            case .down: prefix = "Down"
            case .up: prefix = "Up"
            case .unknown: prefix = "Checking"
            }
            return "\(prefix) · rung \(rung)/\(HostLadder.rungCount)"
        case .idle:
            return "Starting"
        }
    }

    var rttText: String {
        guard let rtt = lastRTT else { return "—" }
        let ms = Double(rtt.wholeNanoseconds) / 1_000_000
        return ms < 10
            ? String(format: "%.2f ms", ms)
            : String(format: "%.0f ms", ms)
    }
}
