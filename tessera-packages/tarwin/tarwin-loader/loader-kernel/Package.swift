// swift-tools-version: 6.2
import PackageDescription

// The loader's use of the kernel's protected data (Tarwin.md sections 7.2,
// 9.5, 25.2 and 25.3): a loaded image instance and a process's entitlements
// in the protected records, and page-in of signed code against them. It is
// a package of its own because TarwinSecurityKernel needs kcore, which the
// loader core does not depend on. Its tests run on the hosted machine, in
// `../hosted/TarwinLoaderProtected`.
let package = Package(
  name: "TarwinLoaderKernel",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinLoaderKernel", targets: ["TarwinLoaderKernel"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-security"),
    .package(name: "TarwinSecurityKernel", path: "../../tarwin-security/security-kernel"),
  ],
  targets: [
    .target(
      name: "TarwinLoaderKernel",
      dependencies: [
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
      ])
  ],
  swiftLanguageModes: [.v6])
