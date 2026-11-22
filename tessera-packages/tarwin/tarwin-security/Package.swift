// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinSecurity",
  products: [
    .library(name: "TarwinSecurity", targets: ["TarwinSecurity"]),
    .library(name: "TarwinSecurityService", targets: ["TarwinSecurityService"]),
  ],
  targets: [
    .target(name: "TarwinSecurity"),
    .target(name: "TarwinSecurityService", dependencies: ["TarwinSecurity"]),
    .testTarget(
      name: "TarwinSecurityTests", dependencies: ["TarwinSecurity", "TarwinSecurityService"],
      path: "tests/TarwinSecurityTests", resources: [.copy("acvp-43.json"), .copy("mldsa65-acvp-signing.bin")]),
  ])
