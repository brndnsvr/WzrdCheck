# WzrdCheck

A native macOS menu bar utility that watches up to 8 hosts with a patient,
decaying ICMP probe ladder. It never gives up on a host — it just slows down.
It tells you the moment something dies, tells you when it returns, and doesn't
hammer anything in between.

## The probe ladder

Every echo request waits up to **5 seconds** for its reply — an unanswered
request is never answered late, so longer windows would just be dead air.
The ladder's decay lives in the **gap** scheduled after each miss instead:

| probe   | 1    | 2    | 3    | 4    | 5    | 6    | 7    | 8    | 9    |
|---------|------|------|------|------|------|------|------|------|------|
| sent at | 0:00 | 0:05 | 0:15 | 0:30 | 1:00 | 2:00 | 3:00 | 4:00 | 5:00 |

Retry immediately, then at 15 s, 30 s, 1 minute — then once a minute.

- Reply on any rung → reset to rung 1 immediately.
- Timeout → wait the rung's gap, then probe the next rung. A host that comes
  back mid-walkout is re-probed within 60 seconds — or by the first 1-minute
  recheck (~65 s worst case) if it returns during the final rung's reply
  window.
- Timeout on rung 9 → host is **DOWN** (5m 05s from first silence).
- DOWN hosts are rechecked after 1 minute, then 2, then every 5 minutes,
  forever, until removed. Each fresh DOWN restarts the recheck ladder at
  1 minute — or immediately, via the ↻ button on a down host's row in the
  menu.
- Two consecutive replies → host is trusted **UP**; probing pauses for the
  configurable sleep interval (default 5 minutes), then trust is re-earned
  with two fresh replies.

Notifications fire **only** on transitions (UP → DOWN, DOWN → UP), never
per probe.

## Building

Requires Xcode 26 command line tools (Swift 6, macOS 26 SDK). No third-party
dependencies.

```
make test    # unit tests (state machine + ICMP packet logic)
make app     # release build, assemble dist/WzrdCheck.app, codesign
make run     # build + launch
```

Signing defaults to the Developer ID Application identity; override with
`make app IDENTITY="Apple Development: Brandon Seaver (RFS4K6HZ9X)"`.

Notifications only deliver from the bundled, signed `.app` — not from a bare
`swift run` binary.

## Implementation notes

- Unprivileged ICMP via `SOCK_DGRAM` (Apple SimplePing approach): no root, no
  helper tool, works inside the App Sandbox. Note that the sandbox needs
  **both** `com.apple.security.network.client` and
  `com.apple.security.network.server`: the echo request goes out under the
  client entitlement, but inbound echo replies on an unconnected datagram
  socket are only delivered with the server entitlement (verified
  empirically — with client alone, `sendto` succeeds and replies are silently
  never delivered). IPv4 and IPv6 (ICMPv6) both supported; replies are
  matched by identifier + sequence so stale replies from earlier rungs are
  discarded.
- The ladder is a pure state machine (`WzrdCheckCore.HostLadder`) driven by
  events and returning commands; all timing lives in the runtime layer. Each
  host runs on its own independent schedule.
- Hosts and settings persist to JSON under Application Support (inside the
  sandbox container). Every host restarts at a clean rung-1 state on launch.
- `WZRDCHECK_TIME_SCALE=60` in the environment compresses all timings 60×
  (debug aid for exercising transitions without waiting 305 real seconds).
  The scaled echo reply timeout is floored at 1 second so live hosts with
  real-world RTTs don't spuriously fail; a fully dead walkout therefore
  takes ~13 s at scale 60 rather than a proportional ~5 s.
- Time-sensitive notifications (break through Focus) are a user setting,
  default off. Delivering them as time-sensitive additionally requires
  signing with `Support/WzrdCheck-TimeSensitive.entitlements` and a
  provisioning profile carrying that entitlement.
