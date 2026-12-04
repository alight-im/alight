// swift-tools-version: 6.2
import PackageDescription

// IPv6 addressing, packet-chain validation, fragmentation, neighbor
// discovery, SLAAC/router discovery and dual-stack endpoint normalization
// (Tarwin section 21.1). It is a package of its own because the network
// composition and its endpoint objects compose over these mechanisms while
// TCP, UDP, filtering and interface rings remain independent lanes.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinNetIPv6", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinNetIPv6", targets: ["TarwinNetIPv6"])],
  targets: [
    .target(name: "TarwinNetIPv6", swiftSettings: [.strictMemorySafety()]),
    .testTarget(name: "TarwinNetIPv6Tests", dependencies: ["TarwinNetIPv6"]),
  ])
