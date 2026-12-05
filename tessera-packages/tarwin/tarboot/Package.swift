// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Tarboot",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "Tarboot", targets: ["Tarboot"]),
    .library(name: "TarbootSet", targets: ["TarbootSet"]),
    .executable(name: "tarboot-set", targets: ["tarboot-set"]),
  ],
  dependencies: [
    .package(path: "../kcore"), .package(path: "../tarwin-boot"),
    .package(path: "../tarwin-security"),
    // Tests only: the kernel loader tarboot's image and certificate checks
    // are held equal to (decision BO-085).
    .package(path: "../tarwin-loader"),
  ],
  targets: [
    .target(name: "Tarboot", dependencies: [
      .product(name: "KCore", package: "kcore"), .product(name: "TarwinBoot", package: "tarwin-boot"),
      .product(name: "TarwinSecurity", package: "tarwin-security"),
    ]),
    // Hosted: packs the boot-set archive tarboot reads.
    .target(name: "TarbootSet", dependencies: [
      "Tarboot", .product(name: "KCore", package: "kcore"),
    ]),
    .executableTarget(name: "tarboot-set", dependencies: ["TarbootSet"]),
    .testTarget(
      name: "TarbootTests",
      dependencies: [
        "Tarboot", "TarbootSet", .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
      ],
      path: "tests/TarbootTests",
      resources: [.copy("SignedBootSet")]),
  ]
)
