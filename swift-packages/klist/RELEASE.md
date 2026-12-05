# 26.12.1

**Project:** Klist  
**Release week:** 2026-12-01 – 2026-12-07

## Highlights

- Klist's public mirror now carries continuous integration and weekly
  source-release scaffolding.

## Added

- CI tests Klist on macOS 27, the iOS 27 simulator and Linux (x86_64 and
  aarch64).
- The reader enforces the klist document grammar: one top-level value, unique
  dictionary keys, strict number, date and data spellings, no bare text and no
  unknown attributes.
- `Klist.data(from:)`, atomic `Klist.write(_:to:)` and `KlistEncoder` write
  canonical klist documents for property-list-shaped values and `Codable`
  manifests, expanding floating-point exponent spellings into the format's
  positional-decimal grammar instead of emitting unreadable documents.

## Validation

- `swiftq run swift test --filter KlistWriterTests` passed on macOS arm64
  through the shared build queue.
- `swiftq run swift test --filter KlistEncoderTests` passed on macOS arm64
  through the shared build queue.
