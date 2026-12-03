// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinSync", platforms: [.macOS(.v15)],
  products: [
    .library(name: "TarwinSync", targets: ["TarwinSync"]),
    .library(name: "TarwinSyncObjects", targets: ["TarwinSyncObjects"]),
  ],
  dependencies: [.package(path: "../tarwin-object")],
  targets: [
    .target(
      name: "TarwinSync",
      // Section 8.1 rule 1: every unsafe construct is written `unsafe`, so
      // `tests/check-kernel-profile.sh` can hold each to its invariant
      // comment (TARWIN-K0003). Section 15.1: a debug build's locks
      // validate their order (`LockOrderDebug`).
      swiftSettings: [
        .strictMemorySafety(), .define("TARWIN_LOCK_ORDER", .when(configuration: .debug)),
      ]),
    .target(
      name: "TarwinSyncObjects",
      dependencies: ["TarwinSync", .product(name: "TarwinObject", package: "tarwin-object")],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinSyncTests",
      dependencies: [
        "TarwinSync", "TarwinSyncObjects", .product(name: "TarwinObject", package: "tarwin-object"),
      ], path: "tests/TarwinSyncTests"),
  ])
