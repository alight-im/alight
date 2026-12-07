// swift-tools-version: 6.2
import PackageDescription

// The verified-loading composition boundary of Tarwin probes (Tarwin §27.4).
// tarwin-probe defines the artifact, verification and dispatcher primitives;
// probe-kernel owns the system call and object lifetime. This package joins
// those primitives to the device trust store, W^X page operations, canonical
// image evidence and the helper-vector/entry-dispatcher sandbox without
// making either lower package know where keys or page tables come from.
let package = Package(
  name: "TarwinProbeVerified",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinProbeVerified", targets: ["TarwinProbeVerified"]),
  ],
  dependencies: [
    .package(name: "tarwin-probe", path: ".."),
    .package(name: "TarwinProbeKernel", path: "../probe-kernel"),
    .package(name: "compiler", path: "../compiler"),
    .package(name: "TarwinSecurity", path: "../../tarwin-security"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "tarwin-object", path: "../../tarwin-object"),
    .package(name: "tarwin-sync", path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinProbeVerified",
      dependencies: [
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeSecurity", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
        .product(name: "TarwinProbeKernel", package: "TarwinProbeKernel"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinProbeVerifiedTests",
      dependencies: [
        "TarwinProbeVerified",
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeSecurity", package: "tarwin-probe"),
        .product(name: "TarwinProbeKernel", package: "TarwinProbeKernel"),
        .product(name: "ProbeAnalysis", package: "compiler"),
        .product(name: "ProbeBuild", package: "compiler"),
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
      ]),
  ])
