// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TVMM",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "TVMM", targets: ["TVMM"]),
    .library(name: "AndroidAgent", targets: ["AndroidAgent"]),
    .executable(name: "tvmm", targets: ["tvmm"]),
  ],
  dependencies: [.package(path: "../kcore"), .package(path: "../tarwin-boot")],
  targets: [
    .target(name: "AndroidWire"),
    .target(name: "AndroidAgent", dependencies: ["AndroidWire"]),
    .target(
      name: "TVMM",
      dependencies: ["AndroidWire", .product(name: "TarwinBoot", package: "tarwin-boot")]),
    // Hosted-side support: the `tvmm run` argument contract and the
    // cloud-init seed builder. Kept out of TVMM so the device models stay
    // Foundation-free for the kernel profile.
    .target(name: "TVMMHost"),
    // `Sources/tvmm` would collide with `Sources/TVMM` on case-insensitive
    // filesystems, so the executable's sources live under tvmm-cli.
    .executableTarget(name: "tvmm", dependencies: ["TVMMHost"], path: "Sources/tvmm-cli"),
    .testTarget(
      name: "TVMMTests",
      dependencies: [
        "TVMM", "AndroidAgent", "AndroidWire", "TVMMHost",
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ],
      path: "tests/TVMMTests"),
  ]
)
