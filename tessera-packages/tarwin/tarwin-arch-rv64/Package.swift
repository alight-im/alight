// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinArchRv64",
  platforms: [.macOS(.v13)],
  products: [.library(name: "TarwinArchRv64", targets: ["TarwinArchRv64"])],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinArchRv64Asm", dependencies: []),
    .target(
      name: "TarwinArchRv64",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .targetItem(name: "TarwinArchRv64Asm", condition: nil),
      ]),
    .testTarget(
      name: "TarwinArchRv64Tests", dependencies: ["TarwinArchRv64"],
      path: "tests/TarwinArchRv64Tests"),
  ]
)
