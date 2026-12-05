# 26.12.1

**Project:** AlightKeys  
**Release week:** 2026-12-01 – 2026-12-07

## Highlights

- AlightKeys' public mirror now carries continuous integration, weekly
  source-release scaffolding and package documentation.

## Added

- CI builds every AlightKeys product and tests the package on macOS 27, the
  iOS 27 simulator and Linux (x86_64 and aarch64).
- The README documents the key hierarchy, sealing envelope, device enrollment
  and pair-key client surface.

## Fixed

- `KeySeal.open` accepts the valid envelope of an empty plaintext; only data
  shorter than the nonce-and-tag envelope is malformed.
- The key client rejects pair-key answers that echo another device, purpose
  or explicitly requested hour, and refuses enrolled or pair key material
  that is not 256 bits instead of admitting it into the hierarchy.

## Validation

- `swiftq run swift test --filter 'KeyClientTests|KeySealTests.emptyPlaintextRoundTrips'`
  passed all 9 tests on macOS arm64 through the shared build queue.
