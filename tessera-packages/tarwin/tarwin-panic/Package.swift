// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinPanic",
  platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinPanic", targets: ["TarwinPanic"])],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinPanic", dependencies: [.product(name: "KCore", package: "kcore")]),
    .testTarget(
      name: "TarwinPanicTests",
      dependencies: ["TarwinPanic", .product(name: "KCore", package: "kcore")],
      path: "tests/TarwinPanicTests"),
  ]
)
