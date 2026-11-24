// swift-tools-version: 6.2
import PackageDescription

// tarboot's root of trust on a SoC secure element implementing DICE
// (Tarwin.md section 5.2; decision BO-080), run against the secure element
// of the hosted machine: its mailbox, its counters, its measurement chain
// and its resets. A package of its own so that `Tarboot` and `TarwinBoot`
// keep depending on nothing of a machine.
let package = Package(
  name: "TarbootSecureElement",
  platforms: [.macOS("26.0")],
  dependencies: [
    .package(path: "../.."),
    .package(path: "../../../kcore"),
    .package(path: "../../../tarwin-boot"),
    .package(path: "../../../tarwin-arch-hosted"),
  ],
  targets: [
    .testTarget(
      name: "SecureElementTests",
      dependencies: [
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ])
  ],
  swiftLanguageModes: [.v5]
)
