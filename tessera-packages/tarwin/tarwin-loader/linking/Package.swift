// swift-tools-version: 6.2
import PackageDescription

// Kernel module linking (Tarwin.md section 7.2 step 3): dependency ordering,
// symbol resolution and the whole-image linkage validation that must complete
// before a relocation write. A package of its own because it composes the
// loader core without becoming part of either the memory-manager or protected
// code-signing integrations.
let package = Package(
  name: "TarwinLoaderLinking",
  platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinLoaderLinking", targets: ["TarwinLoaderLinking"])],
  dependencies: [.package(path: "..")],
  targets: [
    .target(
      name: "TarwinLoaderLinking",
      dependencies: [.product(name: "TarwinLoader", package: "tarwin-loader")]),
    .testTarget(name: "TarwinLoaderLinkingTests", dependencies: ["TarwinLoaderLinking"]),
  ],
  swiftLanguageModes: [.v6])
