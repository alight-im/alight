// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinTrace",
  platforms: [.macOS("26.0")],
  products: [.library(name: "TarwinTrace", targets: ["TarwinTrace"])],
  dependencies: [
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "TarwinTrace",
      dependencies: [
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .testTarget(
      name: "TarwinTraceTests",
      dependencies: [
        "TarwinTrace",
        .product(name: "TarwinObject", package: "tarwin-object"),
      ],
      path: "tests/TarwinTraceTests"),
  ]
)
