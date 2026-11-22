// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinImage",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "TarwinImage", targets: ["TarwinImage"]),
    .library(name: "TarwinImageLink", targets: ["TarwinImageLink"]),
    .executable(name: "tarwin-image-link", targets: ["tarwin-image-link"]),
    .executable(name: "tarwin-image-stage", targets: ["tarwin-image-stage"]),
  ],
  dependencies: [
    .package(path: "../tarwin-loader"),
    .package(path: "../tarboot"),
    .package(path: "../tarwin-boot"),
  ],
  targets: [
    // Kernel-linkable: no allocation, no Foundation. Compiled into the kernel
    // image itself and into tarboot's placement composition.
    .target(name: "TarwinImage"),
    // Hosted: turns a statically linked position-independent ELF into a
    // Tessera-profile kernel image.
    .target(
      name: "TarwinImageLink",
      dependencies: ["TarwinImage", .product(name: "TarwinLoader", package: "tarwin-loader")]),
    .executableTarget(name: "tarwin-image-link", dependencies: ["TarwinImageLink"]),
    // Hosted: stages a kernel image into a flat memory image the way tarboot
    // hands it off, for booting a linked kernel under an emulator.
    .executableTarget(
      name: "tarwin-image-stage",
      dependencies: [
        "TarwinImage",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .testTarget(
      name: "TarwinImageTests", dependencies: ["TarwinImage"], path: "tests/TarwinImageTests"),
    .testTarget(
      name: "TarwinImageLinkTests",
      dependencies: [
        "TarwinImage", "TarwinImageLink",
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "Tarboot", package: "tarboot"),
      ],
      path: "tests/TarwinImageLinkTests"),
  ],
  swiftLanguageModes: [.v6]
)
