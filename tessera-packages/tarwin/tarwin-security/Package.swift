// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinSecurity",
  products: [
    .library(name: "TarwinSecurity", targets: ["TarwinSecurity"]),
    .library(name: "TarwinSecurityService", targets: ["TarwinSecurityService"]),
  ],
  dependencies: [
    // Tests only: the object layer's entitlement mask, read against ours.
    .package(path: "../tarwin-object")
  ],
  targets: [
    .target(name: "TarwinSecurity"),
    .target(name: "TarwinSecurityService", dependencies: ["TarwinSecurity"]),
    .testTarget(
      name: "TarwinSecurityTests", dependencies: ["TarwinSecurity", "TarwinSecurityService"],
      path: "tests/TarwinSecurityTests", resources: [.copy("acvp-43.json"), .copy("mldsa65-acvp-signing.bin")]),
    .testTarget(
      name: "EntitlementParityTests",
      dependencies: ["TarwinSecurity", .product(name: "TarwinObject", package: "tarwin-object")],
      path: "tests/EntitlementParityTests"),
  ])
