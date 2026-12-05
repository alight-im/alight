// swift-tools-version: 6.4
import PackageDescription

/// MeshScale's release version, following the repository convention (see
/// RELEASES.md at the tree root). Pre-1.0 while the protocol surface settles.
let version: String = "0.1.0"

/// Swift 6.4 language settings every target uses, matching the rest of the
/// repository's Swift packages.
let languageSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
  name: "MeshScale",
  platforms: [.macOS(.v26), .iOS(.v18), .tvOS(.v18)],
  products: [
    .library(name: "MeshScaleCore", targets: ["MeshScaleCore"]),
    .library(name: "MeshScaleWireGuard", targets: ["MeshScaleWireGuard"]),
    .library(name: "MeshScaleDNS", targets: ["MeshScaleDNS"]),
    .library(name: "MeshScaleSignal", targets: ["MeshScaleSignal"]),
    .library(name: "MeshScaleRelay", targets: ["MeshScaleRelay"]),
    .library(name: "MeshScaleManagement", targets: ["MeshScaleManagement"]),
    .library(name: "MeshScaleKit", targets: ["MeshScaleKit"]),
    .library(name: "MeshScaleAgent", targets: ["MeshScaleAgent"]),
    .executable(name: "meshscaled", targets: ["meshscaled"]),
    .executable(name: "meshscale", targets: ["meshscale"]),
    .executable(name: "meshscale-management", targets: ["meshscale-management"]),
    .executable(name: "meshscale-signal", targets: ["meshscale-signal"]),
    .executable(name: "meshscale-relay", targets: ["meshscale-relay"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
    .package(url: "https://github.com/apple/swift-nio-extras.git", from: "1.32.0"),
    .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.1"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
    .package(url: "https://github.com/apple/swift-crypto.git", from: "5.1.1"),
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
    .package(path: "../../swift-packages/alight-keys"),
    .package(path: "../../swift-packages/kwift-log"),
    .package(path: "../../swift-packages/kten"),
  ],
  targets: [
    // Everything shared: peers and names, network maps, WireGuard key
    // material, the management/signal/relay wire types and the DNS codec.
    // Foundation + swift-crypto only, so consumer-device targets (iOS, tvOS,
    // watchOS, Windows, Tessera) can link it without a server stack.
    .target(
      name: "MeshScaleCore",
      dependencies: [
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "CryptoExtras", package: "swift-crypto"),
      ],
      swiftSettings: languageSettings
    ),
    // The userspace WireGuard engine: the Noise_IK handshake and transport
    // crypto on swift-crypto, plus the engine protocol platform
    // implementations (NetworkExtension, wireguard-nt, kernel ioctls) sit
    // behind. NIO owns the UDP socket.
    .target(
      name: "MeshScaleWireGuard",
      dependencies: [
        "MeshScaleCore",
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "CryptoExtras", package: "swift-crypto"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // Magic DNS: a resolver that answers mesh names straight out of the
    // network map and forwards everything else upstream.
    .target(
      name: "MeshScaleDNS",
      dependencies: [
        "MeshScaleCore",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // The signaling channel: peers hold a length-prefixed TCP stream to
    // the signal server and exchange sealed rendezvous envelopes for NAT
    // traversal. The target holds both halves — the server executable and
    // the agent are clients of the same types.
    .target(
      name: "MeshScaleSignal",
      dependencies: [
        "MeshScaleCore",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOExtras", package: "swift-nio-extras"),
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // The relay: a TCP-framed, optionally TLS-wrapped fallback path for
    // WireGuard packets when no direct path exists between two peers.
    .target(
      name: "MeshScaleRelay",
      dependencies: [
        "MeshScaleCore",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOExtras", package: "swift-nio-extras"),
        .product(name: "NIOSSL", package: "swift-nio-ssl"),
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // The control plane: enrollment keys, the peer registry and address
    // pool, network-map assembly and distribution, and the TCS bridge that
    // lets a TCS project gate a mesh and publish external routes into it.
    .target(
      name: "MeshScaleManagement",
      dependencies: [
        "MeshScaleCore",
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "HummingbirdCore", package: "hummingbird"),
        .product(name: "HummingbirdTLS", package: "hummingbird"),
        .product(name: "NIOSSL", package: "swift-nio-ssl"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "Kten", package: "kten"),
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // The device-side client: management REST calls, enrollment, and the
    // daemon IPC protocol the CLI and console apps speak. Foundation-only
    // so it links everywhere the agent does.
    .target(
      name: "MeshScaleKit",
      dependencies: [
        "MeshScaleCore",
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // Opens the kernel tunnel device (Linux `/dev/net/tun`, Apple `utun`):
    // the `ioctl` request macros don't import into Swift.
    .target(name: "CMeshScaleTunnel"),
    // The agent: enrolls the device, holds the signal stream, drives the
    // WireGuard engine, the kernel tunnel and routes, and runs Magic DNS.
    .target(
      name: "MeshScaleAgent",
      dependencies: [
        "CMeshScaleTunnel",
        "MeshScaleCore",
        "MeshScaleWireGuard",
        "MeshScaleDNS",
        "MeshScaleSignal",
        "MeshScaleRelay",
        "MeshScaleKit",
        .product(name: "AlightKeys", package: "alight-keys"),
        .product(name: "AlightKeysClient", package: "alight-keys"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    // The CLI front end, kept as a library so tests can drive it.
    .target(
      name: "MeshScaleCLI",
      dependencies: [
        "MeshScaleKit",
        "MeshScaleCore",
      ],
      swiftSettings: languageSettings
    ),
    .executableTarget(
      name: "meshscaled",
      dependencies: [
        "MeshScaleAgent",
        "MeshScaleDNS",
        "MeshScaleWireGuard",
        "MeshScaleKit",
        .product(name: "KwiftLog", package: "kwift-log"),
        .product(name: "KwiftLogShipping", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    .executableTarget(
      name: "meshscale",
      dependencies: ["MeshScaleCLI"],
      swiftSettings: languageSettings
    ),
    .executableTarget(
      name: "meshscale-management",
      dependencies: [
        "MeshScaleManagement",
        .product(name: "KwiftLog", package: "kwift-log"),
        .product(name: "KwiftLogShipping", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    .executableTarget(
      name: "meshscale-signal",
      dependencies: [
        "MeshScaleSignal",
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    .executableTarget(
      name: "meshscale-relay",
      dependencies: [
        "MeshScaleRelay",
        .product(name: "KwiftLog", package: "kwift-log"),
      ],
      swiftSettings: languageSettings
    ),
    .testTarget(
      name: "MeshScaleTests",
      dependencies: [
        "MeshScaleCore",
        "MeshScaleWireGuard",
        "MeshScaleDNS",
        "MeshScaleManagement",
        "MeshScaleAgent",
        .product(name: "AlightKeys", package: "alight-keys"),
        .product(name: "AlightKeysClient", package: "alight-keys"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
      ],
      swiftSettings: languageSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
