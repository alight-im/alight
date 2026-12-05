// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinDebugImage",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinDebugImage", targets: ["TarwinDebugImage"]),
    .executable(name: "tarwin-dump-inspect", targets: ["tarwin-dump-inspect"]),
  ],
  dependencies: [],
  targets: [
    .target(name: "TarwinDebugImage", dependencies: []),
    .target(name: "TarwinDumpInspect", dependencies: ["TarwinDebugImage"]),
    .executableTarget(name: "tarwin-dump-inspect", dependencies: ["TarwinDumpInspect"]),
    .testTarget(
      name: "TarwinDebugImageTests", dependencies: ["TarwinDebugImage", "TarwinDumpInspect"],
      path: "tests/TarwinDebugImageTests"),
  ]
)
