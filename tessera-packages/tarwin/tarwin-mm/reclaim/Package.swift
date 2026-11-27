// swift-tools-version: 6.2
import PackageDescription

// Memory reclamation in depth over tarwin-mm (Tarwin sections 13.6 to 13.10):
// page aging, the reclamation ordering ladder, the compressed pool of many
// segments with its background compactor, the swap file's slot space, and the
// bounded reclamation plans the pressure thread carries out. This package
// composes tarwin-mm's primitives and depends on nothing above layer 1, so by
// Tarwin section 36.1 it stays at layer 1 with it.
let package = Package(
  name: "TarwinMMReclaim",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinMMReclaim", targets: ["TarwinMMReclaim"])],
  dependencies: [
    .package(name: "TarwinMM", path: ".."),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinMMReclaim",
      dependencies: [
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "KCore", package: "kcore"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinMMReclaimTests",
      dependencies: [
        "TarwinMMReclaim",
        .product(name: "TarwinMM", package: "TarwinMM"),
      ]),
  ]
)
