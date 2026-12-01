// swift-tools-version: 6.2
import PackageDescription

// Host side of the end-to-end QEMU boot validation (Tarwin specification
// section 6). The guest image under `guest/` is built by `build-guest.sh`
// for the three bare-metal targets and is not a SwiftPM target.
let package = Package(
  name: "TarwinBootE2E",
  platforms: [.macOS(.v26)],
  targets: [
    .target(name: "BootChainEvidence"),
    .executableTarget(name: "tarwin-boot-e2e", dependencies: ["BootChainEvidence"]),
    .testTarget(name: "BootChainEvidenceTests", dependencies: ["BootChainEvidence"]),
  ],
  swiftLanguageModes: [.v6]
)
