// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "KCore",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "KCore", targets: ["KCore"]),
    .library(name: "KernelProfileCheck", targets: ["KernelProfileCheck"]),
    .executable(name: "tarwin-kernel-check", targets: ["tarwin-kernel-check"]),
  ],
  dependencies: [],
  targets: [
    .target(
      name: "KCore",
      dependencies: [],
      swiftSettings: [
        .enableExperimentalFeature("RawLayout"),
        .unsafeFlags([
          "-enable-builtin-module",
          "-strict-memory-safety",
          "-strict-concurrency=complete",
        ]),
      ]),
    // Host build tools: the section 8.1 kernel profile checks. Never linked
    // into the kernel.
    .target(name: "KernelProfileCheck", dependencies: []),
    .executableTarget(name: "tarwin-kernel-check", dependencies: ["KernelProfileCheck"]),
    .testTarget(
      name: "KernelProfileCheckTests", dependencies: ["KernelProfileCheck"],
      path: "tests/KernelProfileCheckTests"),
    .testTarget(name: "KCoreTests", dependencies: ["KCore"], path: "tests/KCoreTests"),
  ]
)
