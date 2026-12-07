// swift-tools-version: 6.2
import PackageDescription

// The kernel end of LibTessera's diagnostics calls (LibTessera section 20.1;
// Tarwin section 28): the rings `Log.write` and the six `Trace` calls write
// into for the logger and trace services, joined to the native kernel's
// call machine. It is a package of its own because its tests prove the
// trace records against tarwin-trace's parser, and tarwin-trace depends on
// the call layer.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinDiagnosticsKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinDiagnosticsKernel", targets: ["TarwinDiagnosticsKernel"])],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(name: "TarwinProviders", path: "../providers"),
    .package(name: "TarwinSyscallEdge", path: "../edge"),
    .package(name: "TarwinTrace", path: "../../tarwin-trace"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinDiagnosticsKernel",
      dependencies: [
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyscallExact", package: "TarwinSyscallEdge"),
        .product(name: "TarwinTrace", package: "TarwinTrace"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinDiagnosticsKernelTests",
      dependencies: [
        "TarwinDiagnosticsKernel",
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinSyscallExact", package: "TarwinSyscallEdge"),
        .product(name: "TarwinTrace", package: "TarwinTrace"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
