// swift-tools-version: 6.2
import PackageDescription

// The kernel's protected data (Tarwin.md section 25.2) on the hosted
// machine: TarwinSecurityKernel's protected data over the hosted port's
// protected pages.
let package = Package(
  name: "TarwinSecurityHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSecurityHosted", targets: ["TarwinSecurityHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(name: "TarwinSecurityKernel", path: "../security-kernel"),
    .package(path: "../../tarwin-arch-hosted"),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSecurityHosted",
      dependencies: [
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(name: "TarwinSecurityHostedTests", dependencies: ["TarwinSecurityHosted"]),
  ],
  swiftLanguageModes: [.v6])
