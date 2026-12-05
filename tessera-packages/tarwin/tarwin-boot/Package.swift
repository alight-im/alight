// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinBoot",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinBoot", targets: ["TarwinBoot"])],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(
      name: "TarwinBoot", dependencies: [.product(name: "KCore", package: "kcore")],
      swiftSettings: [.enableExperimentalFeature("Volatile")]),
    .testTarget(
      name: "TarwinBootTests", dependencies: ["TarwinBoot"], path: "tests/TarwinBootTests"),
  ]
)
