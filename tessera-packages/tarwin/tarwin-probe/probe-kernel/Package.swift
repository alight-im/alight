// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of Probe objects and of `Probe.attach` (Tarwin
// section 27.4): it joins the attachment, hook points and image dispatcher
// of tarwin-probe to the native kernel's call context. It is a package of
// its own because tarwin-probe is below the call context's packages; its
// folder is not named `kernel` because SwiftPM identifies a local package
// by its folder name and other packages' `kernel` folders are linked into
// the same image. Tarwin section 8.1 rule 1: compiled with strict memory
// safety.
let package = Package(
  name: "TarwinProbeKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinProbeKernel", targets: ["TarwinProbeKernel"])],
  dependencies: [
    .package(name: "tarwin-probe", path: ".."),
    .package(name: "compiler", path: "../compiler"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinProbeKernel",
      dependencies: [
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinProbeKernelTests",
      dependencies: [
        "TarwinProbeKernel",
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
        .product(name: "ProbeAnalysis", package: "compiler"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
