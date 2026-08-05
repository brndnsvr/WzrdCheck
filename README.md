# WzrdCheck

A native macOS menu bar utility that watches up to 8 hosts with a patient,
decaying ICMP probe ladder. It never gives up on a host — it just slows down.
It tells you the moment something dies, tells you when it returns, and doesn't
hammer anything in between.

## The probe ladder

Each rung's value is the ICMP echo **reply timeout** (not a sleep). One echo
request is sent, then the app waits up to N seconds for the reply:

| rung    | 1 | 2 | 3 | 4 | 5 | 6  | 7  | 8  | 9  | 10 |
|---------|---|---|---|---|---|----|----|----|----|----|
| timeout | 1 | 2 | 3 | 4 | 5 | 10 | 20 | 30 | 40 | 60 |

- Reply on any rung → reset to rung 1 immediately.
- Timeout → advance to the next rung.
- Timeout on rung 10 → host is **DOWN** (2m 55s from first silence).
- DOWN hosts get one probe per hour, forever, until removed.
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
  (debug aid for exercising transitions without waiting 175 real seconds).
- Time-sensitive notifications (break through Focus) are a user setting,
  default off. Delivering them as time-sensitive additionally requires
  signing with `Support/WzrdCheck-TimeSensitive.entitlements` and a
  provisioning profile carrying that entitlement.
