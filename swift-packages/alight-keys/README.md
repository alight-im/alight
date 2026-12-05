# AlightKeys

AlightKeys is a Swift 6 package for the symmetric key hierarchy every Alight
service shares. It derives keys deterministically along typed paths with
HKDF-SHA256, seals data with AES-256-GCM contexts and brokers pair keys for
two devices through the Alight key authority.

| Product | What it holds |
| --- | --- |
| `AlightKeys` | Typed derivation paths, hourly rotating keys, acceptance windows, authenticated sealing and the `PairKey` model. |
| `AlightKeysClient` | Device enrollment, locally derived channel and purpose keys, signed authority requests and pair-key retrieval. |

The package depends only on Foundation and swift-crypto, so device targets can
link it without a server stack. It supports macOS 26, iOS 18, tvOS 18,
watchOS 11 and Linux.

## Add AlightKeys to a package

```swift
dependencies: [
  .package(url: "https://github.com/tessera-os/alight-keys.git", from: "26.10.4"),
],
targets: [
  .target(name: "MyApp", dependencies: [
    .product(name: "AlightKeys", package: "alight-keys"),
    .product(name: "AlightKeysClient", package: "alight-keys"),
  ]),
]
```

## Derive a key

```swift
import AlightKeys
import Crypto

let root = SymmetricKey(size: .bits256)
let path = KeyHierarchy.Path([
  KeyHierarchy.Segment("customer", "acme"),
  KeyHierarchy.Segment("user", "u-123"),
  KeyHierarchy.Segment("device", "d-abc"),
])
let deviceKey = try KeyHierarchy.derive(root: root, path: path)
```

Every path segment is one HKDF expansion. An intermediate key can therefore be
handed to a customer's own infrastructure without exposing the hierarchy root,
while keys for different customers, purposes and hours remain independent.

`KeyHierarchy.hourly(key:purpose:hour:)` derives the rotating leaf for a
purpose and epoch hour. `KeyHierarchy.acceptanceWindow(at:)` returns the
current hour and the preceding hour so messages crossing a rotation boundary
remain verifiable without keeping older keys alive.

## Seal with a bound context

```swift
let sealed = try KeySeal.seal(data, with: deviceKey, context: "meshscale-transport")
let opened = try KeySeal.open(sealed, with: deviceKey, context: "meshscale-transport")
```

The wire form is `nonce(12) || ciphertext || tag(16)`. The context is
authenticated data: opening with another context fails with
`KeySeal.SealError.wrongKeyOrContext`, so ciphertext cannot be moved between
purposes.

## Enroll a device and pull a pair key

```swift
import AlightKeysClient

let client = ACSKeyClient(baseURL: URL(string: "https://keys.example.com")!)
let enrollment = try await client.enroll(bootstrap: bootstrapSecret)
let device = client.device(enrollment)
let pair = try await device.pairKey(with: "d-other", purpose: "meshscale-transport")
```

Enrollment trades a one-time bootstrap secret for the device key. After that,
devices derive hourly channel keys locally and authenticate authority requests
with HMAC signatures rather than bearer tokens. A pair-key answer is sealed
under the requesting device's channel key; the other device pulls its own
envelope. The client accepts an answer only when its echoed device, purpose
and explicitly requested hour match the request, and enrolled or pair keys
only when they are 256 bits. `KeyClientSession` is the transport seam, with
`URLSessionKeyTransport` as the system implementation.

## Develop

```sh
swift build
swift test --filter AlightKeysTests
```

CI runs on macOS 27, the iOS 27 simulator and Linux. AlightKeys is developed
in the Tessera monorepo and mirrored here by Cairn; the version is the
`version` constant in `Package.swift`, and `RELEASE.md` holds the current
week's notes.
