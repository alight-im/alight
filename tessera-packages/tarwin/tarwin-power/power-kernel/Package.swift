// swift-tools-version: 6.2
import PackageDescription

// The kernel-profile owner of WakeLock objects and of the power system calls
// (Tarwin section 26.2): it joins tarwin-power's wake-lock table and wake
// alarms to the native kernel's call context and to completion ports. It is
// a package of its own because tarwin-power is below the call context's
// packages. Its folder is not named `kernel` because SwiftPM identifies a
// local package by its folder name and other packages' `kernel` folders are
// linked into the same kernel image.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinPowerKernel", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinPowerKernel", targets: ["TarwinPowerKernel"])],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(name: "TarwinThermal", path: "../thermal"),
    .package(path: "../../tarwin-device"),
    .package(name: "TarwinIPC", path: "../../tarwin-ipc"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-time"),
    .package(name: "TarwinTimeDeep", path: "../../tarwin-time/deep"),
  ],
  targets: [
    .target(
      name: "TarwinPowerKernel",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerPolicy", package: "tarwin-power"),
        .product(name: "TarwinThermal", package: "TarwinThermal"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinIPCObservers", package: "TarwinIPC"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinPowerKernelTests",
      dependencies: [
        "TarwinPowerKernel",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerPolicy", package: "tarwin-power"),
        .product(name: "TarwinThermal", package: "TarwinThermal"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
      ],
      path: "tests/TarwinPowerKernelTests"),
  ])
