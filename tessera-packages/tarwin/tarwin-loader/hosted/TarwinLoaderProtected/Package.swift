// swift-tools-version: 6.2
import PackageDescription

// Page-in of signed code against the kernel's protected code-signing
// records on the hosted machine (Tarwin.md sections 7.2, 25.2 and 25.3).
let package = Package(
  name: "TarwinLoaderProtected",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinLoaderProtected", targets: ["TarwinLoaderProtected"])],
  dependencies: [
    .package(path: "../.."),
    .package(name: "TarwinLoaderKernel", path: "../../loader-kernel"),
    .package(name: "TarwinLoaderMemory", path: "../../loader-memory"),
    .package(name: "TarwinMM", path: "../../../tarwin-mm"),
    .package(name: "TarwinSecurityKernel", path: "../../../tarwin-security/security-kernel"),
    .package(path: "../../../tarwin-security"),
    .package(name: "TarwinSecurityHosted", path: "../../../tarwin-security/hosted"),
    .package(path: "../../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinLoaderProtected",
      dependencies: [
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinLoaderKernel", package: "TarwinLoaderKernel"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityHosted", package: "TarwinSecurityHosted"),
      ]),
    .testTarget(
      name: "TarwinLoaderProtectedTests",
      dependencies: [
        "TarwinLoaderProtected",
        .product(name: "TarwinLoaderKernel", package: "TarwinLoaderKernel"),
        .product(name: "TarwinLoaderMemory", package: "TarwinLoaderMemory"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
  ],
  swiftLanguageModes: [.v6])
