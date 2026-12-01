// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinConformance",
  dependencies: [
    .package(path: "../tarwin-arch-aarch64"),
    .package(path: "../tarwin-arch-x64"),
    .package(path: "../tarwin-arch-rv64"),
    .package(path: "../tarwin-mm"),
    .package(path: "../tarwin-ipc"),
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-sched"),
    .package(path: "../tarwin-time"),
    .package(path: "../tarwin-hv"),
    .package(path: "../tarwin-probe"),
  ],
  targets: [
    .target(name: "Acceptance"),
    .target(name: "QemuMatrix"),
    .executableTarget(name: "tarwin-conformance", dependencies: ["Acceptance"]),
    .executableTarget(name: "tarwin-qemu-matrix", dependencies: ["QemuMatrix"]),
    .testTarget(
      name: "AcceptanceTests", dependencies: ["Acceptance"], path: "tests/AcceptanceTests"),
    .testTarget(
      name: "MemoryConformanceTests",
      dependencies: [
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ],
      path: "tests/MemoryConformanceTests"),
    .testTarget(
      name: "ObjectConformanceTests",
      dependencies: [.product(name: "TarwinObject", package: "tarwin-object")],
      path: "tests/ObjectConformanceTests"),
    .testTarget(
      name: "SchedulerConformanceTests",
      dependencies: [.product(name: "TarwinSched", package: "tarwin-sched")],
      path: "tests/SchedulerConformanceTests"),
    .testTarget(
      name: "IPCConformanceTests",
      dependencies: [
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
      ],
      path: "tests/IPCConformanceTests"),
    .testTarget(
      name: "LimitsConformanceTests",
      dependencies: [
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
      ],
      path: "tests/LimitsConformanceTests"),
    .testTarget(
      name: "QemuMatrixTests", dependencies: ["QemuMatrix"], path: "tests/QemuMatrixTests"),
  ])
