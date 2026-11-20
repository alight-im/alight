// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinMM",
  platforms: [.macOS(.v13)],
  products: [.library(name: "TarwinMM", targets: ["TarwinMM"])],
  dependencies: [.package(path: "../kcore"), .package(path: "../tarwin-syscall"), .package(path: "../tarwin-object")],
  targets: [
    .target(name: "TarwinMM", dependencies: [.product(name: "KCore", package: "kcore"), .product(name: "TarwinSyscall", package: "tarwin-syscall"), .product(name: "TarwinABI", package: "tarwin-syscall"), .product(name: "TarwinObject", package: "tarwin-object")]),
    .testTarget(name: "TarwinMMTests", dependencies: ["TarwinMM"], path: "tests/TarwinMMTests"),
  ]
)
