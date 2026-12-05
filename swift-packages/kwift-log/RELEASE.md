# 26.12.1

**Project:** KwiftLog  
**Release week:** 2026-12-01 – 2026-12-07

## Highlights

- KwiftLog's public mirror now carries continuous integration and weekly
  source-release scaffolding.

## Added

- CI builds and tests KwiftLog on macOS 27, the iOS 27 simulator and Linux
  (x86_64 and aarch64).

## Fixed

- Per-subsystem runtime thresholds inherit down the dot-separated subsystem
  hierarchy, so an operator can configure `tessera` or `tessera.net` once;
  exact and longer-prefix overrides win, while unrelated identifiers with the
  same leading text keep the default threshold.
- HTTP log shipping keeps unsent entries in one bounded buffer rather than an
  unbounded asynchronous queue, caps each POST at the batch size, and requeues
  a failed batch ahead of newer entries without dropping or reordering it.

## Validation

- `swiftq run swift test --filter HTTPLogShipperTests` passed on macOS arm64
  through the shared build queue.
