// swift-tools-version: 6.2
import PackageDescription

// The kernel's protected data (Tarwin.md section 25.2) on the hosted
// machine: the record tables of TarwinSecurity over the hosted port's
// protected pages, written only through the gated writer.
let package = Package(
  name: "TarwinSecurityHosted",
  platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinSecurityHosted", targets: ["TarwinSecurityHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-arch-hosted"),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSecurityHosted",
      dependencies: [
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(name: "TarwinSecurityHostedTests", dependencies: ["TarwinSecurityHosted"]),
  ],
  swiftLanguageModes: [.v6])
