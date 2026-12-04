// swift-tools-version: 6.2
import PackageDescription

// The kernel half of `Process.launch` (Tarwin section 11.2; LibTessera
// section 11.2 and 11.3): the queue that carries an application's launch
// request, with the handles it gives its child, to the Launcher service,
// and the Launcher's answer back to the application's completion port. It
// is a package of its own because it needs the completion-port packages,
// which the call kernel itself does not.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinLaunchKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinLaunchKernel", targets: ["TarwinLaunchKernel"])],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(name: "TarwinProviders", path: "../providers"),
    .package(name: "TarwinDevice", path: "../../tarwin-device"),
    .package(name: "TarwinIPC", path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinLaunchKernel",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinLaunchKernelTests",
      dependencies: [
        "TarwinLaunchKernel",
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ]),
  ])
