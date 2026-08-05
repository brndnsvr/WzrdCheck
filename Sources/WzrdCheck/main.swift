// Placeholder entry point; replaced by the SwiftUI app in the UI phase.
// For now: a live smoke test of the resolver + unprivileged ICMP prober.

func smokeProbe(_ host: String, timeout: Duration = .seconds(2)) async {
    do {
        let address = try await Resolver.resolve(host)
        let outcome = await ICMPProber.probe(
            address: address,
            identifier: 0x5A5A,
            sequence: 1,
            timeout: timeout
        )
        switch outcome {
        case .reply(let rtt):
            let ms = Double(rtt.wholeNanoseconds) / 1_000_000
            print("\(host) [\(address.numericHost)] reply in \(String(format: "%.2f", ms)) ms")
        case .timedOut:
            print("\(host) [\(address.numericHost)] timed out")
        }
    } catch {
        print("\(host) resolve failed: \(error.localizedDescription)")
    }
}

await smokeProbe("127.0.0.1")
await smokeProbe("::1")
await smokeProbe("1.1.1.1")
await smokeProbe("one.one.one.one")
await smokeProbe("203.0.113.1")          // TEST-NET-3: must time out
await smokeProbe("not-a-real-host.invalid") // must fail validation
