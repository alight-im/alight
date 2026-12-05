// swift-tools-version: 6.0
import PackageDescription

let languageSettings: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
  name: "AlightKeys",
  platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11)],
  products: [
    .library(name: "AlightKeys", targets: ["AlightKeys"]),
    .library(name: "AlightKeysClient", targets: ["AlightKeysClient"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-crypto.git", from: "5.1.1"),
  ],
  targets: [
    // The symmetric key hierarchy every Alight service shares: deterministic
    // derivation along typed paths (customer, user, device, purpose, hour),
    // AES-256-GCM sealing, pair-key brokering. Foundation + swift-crypto
    // only, so consumer-device targets can link it without a server stack.
    .target(
      name: "AlightKeys",
      dependencies: [.product(name: "Crypto", package: "swift-crypto")],
      swiftSettings: languageSettings
    ),
    // The device-side client of the ACS key authority: enrollment,
    /// request signing, pair-key pulling. Foundation networking only —
    /// no server stack — so mesh agents and consumer devices link just
    /// this.
    .target(
      name: "AlightKeysClient",
      dependencies: ["AlightKeys", .product(name: "Crypto", package: "swift-crypto")],
      swiftSettings: languageSettings
    ),
    .testTarget(
      name: "AlightKeysTests",
      dependencies: ["AlightKeys"],
      swiftSettings: languageSettings
    ),
  ]
)
