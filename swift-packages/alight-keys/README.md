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

The complete guide is `../../docs/swift-packages/Sources/SwiftPackagesDocumentation/AlightKeysGuide.swift`.

## Develop

```sh
swiftq run kcode build --no-kios
swiftq run kcode test --no-kios --filter AlightKeysTests
```

CI runs on macOS 27, the iOS 27 simulator and Linux. AlightKeys is developed
in the Tessera monorepo and mirrored here by Cairn; the version is the
`version` constant in `Package.swift`, and `RELEASE.md` holds the current
week's notes.
