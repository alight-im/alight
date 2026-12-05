// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinPackaging",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPackaging", targets: ["TarwinPackaging"]),
    .executable(name: "tarwin-package-check", targets: ["tarwin-package-check"]),
    .executable(name: "tarwin-package-pack", targets: ["tarwin-package-pack"]),
  ],
  dependencies: [
    .package(path: "../kcore"),
    .package(path: "../tarboot"),
    .package(path: "../tarwin-boot"),
    .package(path: "../tarwin-image"),
    .package(path: "../tarwin-security"),
    .package(path: "../tarwin-update"),
    .package(path: "../trfs"),
  ],
  targets: [
    .target(
      name: "TarwinPackaging",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinImageLink", package: "tarwin-image"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TarwinUpdateAuthority", package: "tarwin-update"),
        .product(name: "TarwinFAT", package: "trfs"),
        .product(name: "TarwinFsWire", package: "trfs"),
        .product(name: "TarwinReadOnlyFS", package: "trfs"),
      ]),
    .executableTarget(
      name: "tarwin-package-check",
      dependencies: [
        "TarwinPackaging",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TarwinUpdateAuthority", package: "tarwin-update"),
      ]),
    .executableTarget(
      name: "tarwin-package-pack",
      dependencies: [
        "TarwinPackaging",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TarwinUpdateAuthority", package: "tarwin-update"),
      ]),
    .testTarget(
      name: "TarwinPackagingTests",
      dependencies: [
        "TarwinPackaging",
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinImageLink", package: "tarwin-image"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TarwinUpdateAuthority", package: "tarwin-update"),
        .product(name: "TarwinFAT", package: "trfs"),
        .product(name: "TarwinReadOnlyFS", package: "trfs"),
      ],
      path: "tests/TarwinPackagingTests",
      resources: [.copy("Fixtures")]),
  ],
  swiftLanguageModes: [.v6]
)
