// swift-tools-version: 6.4
import PackageDescription

/// KwiftDB's release version. CI releases it when it names the current
/// release week (RELEASES.md).
let version: String = "26.12.1"

/// Settings SwiftNIO QUIC's public API needs from code that uses it.
/// Swift 6.4 language settings every target uses: approachable concurrency
/// (nonisolated async functions run on the caller's actor; conformances may be
/// isolated), explicit `any`, and imports that must name what they use.
let languageSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

/// SwiftNIO QUIC gates its API on `anyAppleOS` availability.
let quicSettings: [SwiftSetting] = languageSettings + [
  .enableExperimentalFeature("AnyAppleOSAvailability")
]

let package = Package(
  name: "KwiftDB",
  // SwiftNIO QUIC needs the 27 releases on Apple platforms, so every
  // KwiftDBQUIC type is `@available(anyAppleOS 27, *)`.
  platforms: [.iOS(.v17), .macOS(.v26)],
  products: [
    .library(name: "KwiftDB", targets: ["KwiftDB"]),
    .library(name: "KwiftDBQUIC", targets: ["KwiftDBQUIC"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.104.0"),
    // 0.7 brings swift-network-evolution 0.5, which stops trapping when a peer's address changes mid-send (unfinalized frames dropped on a non-current path).
    .package(url: "https://github.com/apple/swift-nio-quic.git", .upToNextMinor(from: "0.7.0")),
    .package(url: "https://github.com/apple/swift-nio-quic-helpers.git", .upToNextMinor(from: "0.1.1")),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.12.1"),
    // Test-only certificate generation uses the same X.509 stack SwiftNIO
    // QUIC already resolves, declared directly so SwiftPM lets the test
    // target import it.
    .package(url: "https://github.com/apple/swift-asn1.git", from: "1.7.4"),
    .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.1"),
    .package(url: "https://github.com/apple/swift-crypto.git", from: "5.1.1"),
  ],
  targets: [
    .target(name: "CKwiftDBFileLock"),
    // The database, its functions and the sync engines. No networking, so it
    // also builds for WebAssembly.
    .target(
      name: "KwiftDB",
      dependencies: [
        .target(name: "CKwiftDBFileLock", condition: .when(platforms: [.linux, .android, .macOS, .iOS, .tvOS, .watchOS, .visionOS, .macCatalyst])),
        .product(name: "Logging", package: "swift-log"),
      ],
      // No unsafe optimization flags: they make the package unusable as a
      // dependency. Storage hot paths use memcmp and unsafe buffers instead.
      swiftSettings: languageSettings
    ),
    // The sync engines over QUIC (spec section 8.6), on SwiftNIO.
    .target(
      name: "KwiftDBQUIC",
      dependencies: [
        "KwiftDB",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOQUIC", package: "swift-nio-quic"),
        .product(name: "NIOQUICHelpers", package: "swift-nio-quic-helpers"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: quicSettings
    ),
    // Store write and read latency at scale, run alone (``kwiftdb-store-benchmark``).
    .executableTarget(name: "kwiftdb-store-benchmark", dependencies: ["KwiftDB"], swiftSettings: languageSettings),
    // The process ReplicationCrashRecoveryTests kills mid-write.
    .executableTarget(name: "kwiftdb-crash-writer", dependencies: ["KwiftDB"], swiftSettings: languageSettings),
    .testTarget(name: "KwiftDBTests", dependencies: ["KwiftDB", "kwiftdb-crash-writer"], swiftSettings: languageSettings),
    .testTarget(
      name: "KwiftDBQUICTests",
      dependencies: [
        "KwiftDB",
        "KwiftDBQUIC",
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "SwiftASN1", package: "swift-asn1"),
        .product(name: "X509", package: "swift-certificates"),
      ],
      swiftSettings: quicSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
