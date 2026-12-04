// swift-tools-version: 6.2
import PackageDescription

// Object-rights revocation, downgrade and handle-name edge machinery
// (Tarwin section 9). The package depends only on the object layer, so by
// Tarwin section 36.1 it sits with that layer and nothing below it may depend
// on it.
let package = Package(
  name: "TarwinObjectRevoke",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "TarwinObjectRevoke", targets: ["TarwinObjectRevoke"])
  ],
  dependencies: [
    .package(name: "TarwinObject", path: "..")
  ],
  targets: [
    .target(
      name: "TarwinObjectRevoke",
      dependencies: [.product(name: "TarwinObject", package: "TarwinObject")],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinObjectRevokeTests",
      dependencies: ["TarwinObjectRevoke"],
      path: "Tests/TarwinObjectRevokeTests"),
  ])
