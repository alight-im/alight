// swift-tools-version: 6.2
import PackageDescription

// Explicit-rights KMetal object sharing on Tarwin (Tarwin.md section 22.6):
// the composition between the kernel-facing GPU sharing registry and the
// family-independent KMetal buffer and texture tables. A package of its own
// so the contract's core stays free of Tarwin's object/job proof types.
let package = Package(
  name: "TarwinKMetalSharing",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinKMetalSharing", targets: ["TarwinKMetalSharing"])],
  dependencies: [
    .package(name: "TarwinKMetal", path: ".."),
    .package(name: "TarwinGPU", path: "../.."),
    .package(path: "../../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinKMetalSharing",
      dependencies: [
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
    .testTarget(
      name: "TarwinKMetalSharingTests",
      dependencies: [
        "TarwinKMetalSharing",
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ]
)
