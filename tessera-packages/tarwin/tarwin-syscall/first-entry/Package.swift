// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinFirstEntry", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinArmBootstrap", targets: ["TarwinArmBootstrap"]),
    .library(name: "TarwinX64Bootstrap", targets: ["TarwinX64Bootstrap"]),
    .library(name: "TarwinRvBootstrap", targets: ["TarwinRvBootstrap"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-ipc"),
  ],
  targets: [
    .target(
      name: "TarwinArmBootstrap",
      dependencies: [
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinX64Bootstrap",
      dependencies: [
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinFirstEntryTests",
      dependencies: [
        "TarwinArmBootstrap", "TarwinX64Bootstrap", "TarwinRvBootstrap",
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
      ]),
    .target(
      name: "TarwinRvBootstrap",
      dependencies: [
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
      ],
      swiftSettings: [.strictMemorySafety()]),
  ])
