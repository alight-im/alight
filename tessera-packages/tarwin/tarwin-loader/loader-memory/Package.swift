// swift-tools-version: 6.2
import PackageDescription

// An image instance's memory over the kernel's memory manager (Tarwin.md
// sections 7.2 step 3, 7.4, 13.3 and 25.3): the conformer of
// `ImageInstanceMemory` over `TarwinMM`'s address spaces and memory objects.
// A package of its own because the loader core and `TarwinLoaderKernel` do
// not depend on the memory manager. Its memory-manager integration tests run
// on the hosted machine, in `../hosted/TarwinLoaderProtected`; package-local
// tests cover ownership invariants directly.
let package = Package(
  name: "TarwinLoaderMemory",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinLoaderMemory", targets: ["TarwinLoaderMemory"])],
  dependencies: [
    .package(path: ".."),
    .package(name: "TarwinLoaderKernel", path: "../loader-kernel"),
    .package(name: "TarwinLoaderLinking", path: "../linking"),
    .package(path: "../../tarwin-security"),
    .package(name: "TarwinSecurityKernel", path: "../../tarwin-security/security-kernel"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
  ],
  targets: [
    .target(
      name: "TarwinLoaderMemory",
      dependencies: [
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinLoaderKernel", package: "TarwinLoaderKernel"),
        .product(name: "TarwinLoaderLinking", package: "TarwinLoaderLinking"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
      ]),
    .testTarget(
      name: "TarwinLoaderMemoryTests",
      dependencies: [
        "TarwinLoaderMemory",
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinLoaderLinking", package: "TarwinLoaderLinking"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ])
  ],
  swiftLanguageModes: [.v6])
