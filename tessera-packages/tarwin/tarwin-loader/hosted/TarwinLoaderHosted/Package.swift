// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinLoaderHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinLoaderHosted", targets: ["TarwinLoaderHosted"])],
  dependencies: [
    .package(path: "../.."),
    .package(name: "TarwinMMHosted", path: "../../../tarwin-mm/hosted/TarwinMMHosted"),
    .package(path: "../../../tarwin-task"),
    .package(path: "../TarwinLoaderProtected"),
    .package(path: "../../../tarwin-security"),
    .package(name: "TarwinSecurityHosted", path: "../../../tarwin-security/hosted"),
    .package(path: "../../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(name: "TarwinLoaderHosted", dependencies: [
      .product(name: "TarwinLoader", package: "tarwin-loader"),
      .product(name: "TarwinMMHosted", package: "TarwinMMHosted"),
      .product(name: "TarwinTaskProtocol", package: "tarwin-task"),
      .product(name: "TarwinLoaderProtected", package: "TarwinLoaderProtected"),
      .product(name: "TarwinSecurity", package: "tarwin-security"),
      .product(name: "TarwinSecurityHosted", package: "TarwinSecurityHosted"),
    ]),
    .testTarget(name: "TarwinLoaderHostedTests", dependencies: [
      "TarwinLoaderHosted",
      .product(name: "TarwinLoader", package: "tarwin-loader"),
      .product(name: "TarwinSecurity", package: "tarwin-security"),
      .product(name: "TarwinSecurityHosted", package: "TarwinSecurityHosted"),
      .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
    ]),
  ]
)
