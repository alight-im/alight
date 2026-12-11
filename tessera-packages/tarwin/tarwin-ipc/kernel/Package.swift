// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of IPC objects (Tarwin section 16): it joins the
// tarwin-ipc tables to the native kernel's call context. It is a package of
// its own because the call context's packages depend on tarwin-ipc.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinIPCKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinIPCKernel", targets: ["TarwinIPCKernel"])],
  dependencies: [
    .package(name: "TarwinIPC", path: ".."),
    .package(name: "TarwinIPCServices", path: "../services"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "TarwinChannelCalls", path: "../../tarwin-syscall/channel-calls"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-sched"),
    .package(name: "TarwinSchedKernel", path: "../../tarwin-sched/sched-kernel"),
    .package(name: "TarwinTimeDeep", path: "../../tarwin-time/deep"),
  ],
  targets: [
    .target(
      name: "TarwinIPCKernel",
      dependencies: [
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinIPCChannels", package: "TarwinIPC"),
        .product(name: "TarwinIPCObservers", package: "TarwinIPC"),
        .product(name: "TarwinIPCServices", package: "TarwinIPCServices"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinChannelCalls", package: "TarwinChannelCalls"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSchedKernel", package: "TarwinSchedKernel"),
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinIPCKernelTests",
      dependencies: [
        "TarwinIPCKernel",
        .product(name: "TarwinIPCRoundTrip", package: "TarwinIPC"),
        .product(name: "TarwinIPCServices", package: "TarwinIPCServices"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSchedKernel", package: "TarwinSchedKernel"),
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
      ]),
  ])
