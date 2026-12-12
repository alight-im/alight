// swift-tools-version: 6.2
import PackageDescription

// Tarwin §34 massive-scale conformance: the section 32 populations sustained
// rather than boundary-admitted — tens of thousands of handles, messages,
// timers, completion operations, threads, mappings and connections live at
// once, exercised through the production kernel primitives on the host.
let package = Package(
  name: "TarwinScaleConformance",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-sched"),
    .package(path: "../../tarwin-time"),
    .package(path: "../../tarwin-mm"),
    .package(path: "../../tarwin-task"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-arch-hosted"),
    .package(path: "../../tarwin-hv"),
    .package(path: "../../tarwin-net/tcp"),
    .package(path: "../../tarwin-probe"),
    .package(path: "../../tarwin-probe/probe-kernel"),
  ],
  targets: [
    .testTarget(
      name: "ScaleConformanceTests",
      dependencies: [
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinTaskCore", package: "tarwin-task"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinTCP", package: "tcp"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeKernel", package: "probe-kernel"),
      ],
      path: "tests/ScaleConformanceTests")
  ])
