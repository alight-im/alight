// swift-tools-version: 6.2
import PackageDescription

// The kernel-image boot options and handoff depth of Tarwin sections 7.5 and
// 7.6: the per-train meaning of the command-option bits the boot information
// block carries, the completeness validation a kernel of the train window
// runs on the block before trusting a field of it, and the uniform staged
// placement draw for both tarboot's boot path and the running kernel's soft
// reboot. It is a package of its own because it
// sits above tarwin-image's constants and tarwin-boot's block primitives,
// which the kernel composition joins from here.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinBootOpts",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinBootOpts", targets: ["TarwinBootOpts"])],
  dependencies: [
    .package(name: "TarwinImage", path: ".."),
    .package(path: "../../tarboot"),
    .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-security"),
  ],
  targets: [
    .target(
      name: "TarwinBootOpts",
      dependencies: [
        .product(name: "TarwinImage", package: "TarwinImage"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinBootOptsTests",
      dependencies: [
        "TarwinBootOpts",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinImage", package: "TarwinImage"),
        .product(name: "TarwinImageLink", package: "TarwinImage"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
  ]
)
