// swift-tools-version: 6.2
import PackageDescription

// Tarwin sections 28.4 and 30.1: what a kernel composition's
// `PanicPlatform` does with the panic package's capture area and the trace
// package's record writer, kernel log and trace rings. It is a package of
// its own so that `TarwinPanic` keeps depending on nothing but `kcore`
// (decisions PN-001, PN-039).
let package = Package(
  name: "TarwinPanicRecord",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinPanicRecord", targets: ["TarwinPanicRecord"]),
    .executable(name: "tarwin-panic-inspect", targets: ["tarwin-panic-inspect"]),
  ],
  dependencies: [
    .package(name: "TarwinPanic", path: ".."),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-trace"),
    .package(path: "../../tarwin-trace/debug-image"),
  ],
  targets: [
    .target(
      name: "TarwinPanicRecord",
      dependencies: [
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinDebugImage", package: "debug-image"),
      ], swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinPanicInspect",
      dependencies: [
        "TarwinPanicRecord",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ]),
    .executableTarget(
      name: "tarwin-panic-inspect",
      dependencies: [
        "TarwinPanicInspect",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ]),
    .testTarget(
      name: "TarwinPanicRecordTests",
      dependencies: [
        "TarwinPanicRecord", "TarwinPanicInspect",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinDebugImage", package: "debug-image"),
      ]),
  ]
)
