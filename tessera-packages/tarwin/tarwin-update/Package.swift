// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinUpdate",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinUpdate", targets: ["TarwinUpdate"])],
  dependencies: [
    .package(path: "../kcore"), .package(path: "../tarwin-boot"), .package(path: "../trfs"),
    .package(path: "../tarboot"),
  ],
  targets: [
    .target(
      name: "TarwinUpdate",
      dependencies: [.product(name: "TarwinBoot", package: "tarwin-boot")]),
    .executableTarget(
      name: "tarwin-update-bench",
      dependencies: ["TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot")]),
    .executableTarget(
      name: "tarwin-changes-check",
      dependencies: ["TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot")]),
    .testTarget(
      name: "TarwinUpdateTests",
      dependencies: [
        "TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TRFS", package: "trfs"), .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinFAT", package: "trfs"), .product(name: "Tarboot", package: "tarboot"),
      ],
      path: "tests/TarwinUpdateTests"),
  ]
)
