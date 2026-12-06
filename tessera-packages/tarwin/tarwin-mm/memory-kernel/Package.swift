// swift-tools-version: 6.2
import PackageDescription

// The kernel's owner of Memory objects and user address spaces over the
// native call context (decision MM-221): the `MemoryCallContext` of
// TarwinMMCalls for a kernel whose calls run on `KernelCallContext`. It
// depends on the call layer, so by Tarwin section 36.1 it sits above
// tarwin-syscall; tarwin-mm itself stays at layer 1.
//
// The folder is not named `kernel`: SwiftPM identifies a local package by its
// folder name, and other packages' kernel folders are linked into the same
// image.
let package = Package(
  name: "TarwinMemoryKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinMemoryKernel", targets: ["TarwinMemoryKernel"])],
  dependencies: [
    .package(name: "TarwinMM", path: ".."),
    .package(name: "TarwinMMCalls", path: "../calls"),
    .package(name: "TarwinMMReclaim", path: "../reclaim"),
    .package(name: "TarwinMMVirt", path: "../virt"),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-security"),
    .package(name: "TarwinSecurityKernel", path: "../../tarwin-security/security-kernel"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinMemoryKernel",
      dependencies: [
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMCalls", package: "TarwinMMCalls"),
        .product(name: "TarwinMMReclaim", package: "TarwinMMReclaim"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "TarwinMMVirtReclaim", package: "TarwinMMVirt"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinMemoryKernelTests",
      dependencies: [
        "TarwinMemoryKernel",
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMCalls", package: "TarwinMMCalls"),
        .product(name: "TarwinMMReclaim", package: "TarwinMMReclaim"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
