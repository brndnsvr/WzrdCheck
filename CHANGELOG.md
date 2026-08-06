# Changelog

All notable changes to WzrdCheck are documented in this file. The format is
based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
project adheres to [Semantic Versioning](https://semver.org/).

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
