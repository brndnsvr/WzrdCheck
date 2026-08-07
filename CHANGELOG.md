# Changelog

All notable changes to WzrdCheck are documented in this file. The format is
based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Down hosts show a ↻ button in the menu that retries immediately, cutting
  the recheck wait short instead of waiting out the timer. A failed manual
  retry restarts the current recheck delay rather than escalating the
  ladder, so impatient clicking never slows the automatic cadence.

## [1.1.0] - 2026-08-07

### Changed
- Probe ladder reworked: every probe now uses a fixed 5-second reply timeout,
  with the decay moved into escalating gaps after each miss — retries go out
  immediately, then at 15 s, 30 s, and 1 minute from first silence, then once
  a minute. A host is marked DOWN after 9 straight misses — 5m 05s from first
  silence instead of 2m 55s — so a quick host reboot no longer false-alarms.
- DOWN hosts are now rechecked after 1 minute, then 2, then every 5 minutes
  (previously once per hour): recovery is noticed within minutes instead of
  up to an hour. Each fresh DOWN restarts the recheck ladder at 1 minute.
- The menu shows a live "next probe in …" countdown during walkout gaps,
  not just while waiting for a down-host recheck.
- `WZRDCHECK_TIME_SCALE` now floors the scaled reply timeout at 1 second so
  compressed-time testing doesn't spuriously fail live hosts over slow links.
- `WzrdCheckCore.HostLadder` API: `rungTimeouts`/`hourlyInterval`/
  `hourlyProbeTimeout` replaced by `probeTimeout`/`rungGaps`/`recheckDelays`;
  the `hourly` mode, event, and command cases are renamed to `recheck` and a
  `waitBeforeProbe` command carries the walkout gaps.

### Fixed
- Settings no longer shows a stray "5" next to the healthy-sleep field; the
  field is now properly labeled "Duration".
- Unbundled dev runs (`swift run`) now register as an accessory app so the
  Settings window can actually receive keyboard input.

## [1.0.0] - 2026-08-06

### Added
- Menu bar utility monitoring up to 8 hosts (IPv4, IPv6, or hostname) with
  per-host independent scheduling.
- Ten-rung decaying probe ladder: ICMP echo reply timeouts of
  1, 2, 3, 4, 5, 10, 20, 30, 40, 60 seconds; a reply on any rung resets to
  rung 1, a timeout on rung 10 marks the host DOWN (2m 55s from first silence).
- DOWN hosts are probed once per hour, forever, until removed.
- Two-reply trust rule: two consecutive replies mark a host UP and pause
  probing for a configurable sleep interval (default 5 minutes); trust is
  re-earned after every wake.
- Unprivileged ICMP/ICMPv6 via SOCK_DGRAM: no root, no helper tool, fully
  App Sandbox compatible.
- Notifications on state transitions only (host down / host recovered), with
  stable per-host identifiers so newer alerts replace older ones, delivery
  while the app is frontmost, and an optional time-sensitive setting.
- Settings: host add/remove/edit with inline validation, sleep interval
  (value + unit), launch at login, time-sensitive notifications toggle.
- JSON persistence under Application Support; hosts restore to a clean
  rung-1 state on relaunch.
