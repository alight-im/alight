// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinSync", platforms: [.macOS(.v26)],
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
        // The sequence lock's publication and validation fences are compiler
        // builtins, as in kcore; every kernel-profile compile of this module
        // already passes the same flag.
        .unsafeFlags(["-enable-builtin-module"]),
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
