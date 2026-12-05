// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinPower",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPower", targets: ["TarwinPower"]),
    .library(name: "TarwinPowerCalls", targets: ["TarwinPowerCalls"]),
    .library(name: "TarwinPowerPolicy", targets: ["TarwinPowerPolicy"]),
    .library(name: "TarwinPowerDevices", targets: ["TarwinPowerDevices"]),
    .library(name: "TarwinPowerFirmware", targets: ["TarwinPowerFirmware"]),
    .library(name: "TarwinPowerHosted", targets: ["TarwinPowerHosted"]),
    .library(name: "TarwinPowerACPI", targets: ["TarwinPowerACPI"]),
  ],
  dependencies: [
    .package(path: "../tarwin-sched"),
    .package(path: "../tarwin-time"),
    .package(path: "../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../tarwin-syscall/providers"),
    .package(path: "../tarwin-trace"),
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-ipc"),
    .package(path: "../tarwin-device"),
    .package(path: "../tarwin-boot"),
    .package(path: "../kcore"),
    .package(path: "../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinPower",
      dependencies: [
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ]),
    .target(
      name: "TarwinPowerCalls",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
      ]),
    .target(
      name: "TarwinPowerPolicy",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
      ]),
    .target(
      name: "TarwinPowerDevices",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinDevice", package: "tarwin-device"),
      ]),
    .target(
      name: "TarwinPowerFirmware",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ]),
    .target(
      name: "TarwinPowerHosted",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .target(
      name: "TarwinPowerACPI",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinFirmware", package: "tarwin-device"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ]),
    .testTarget(
      name: "TarwinPowerACPITests",
      dependencies: [
        "TarwinPower", "TarwinPowerACPI",
        .product(name: "TarwinFirmware", package: "tarwin-device"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ],
      path: "tests/TarwinPowerACPITests"),
    .testTarget(
      name: "TarwinPowerHostedTests",
      dependencies: [
        "TarwinPower", "TarwinPowerHosted",
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ],
      path: "tests/TarwinPowerHostedTests"),
    .testTarget(
      name: "TarwinPowerFirmwareTests",
      dependencies: [
        "TarwinPower", "TarwinPowerFirmware",
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ],
      path: "tests/TarwinPowerFirmwareTests"),
    .testTarget(
      name: "TarwinPowerDevicesTests",
      dependencies: [
        "TarwinPower", "TarwinPowerDevices",
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ],
      path: "tests/TarwinPowerDevicesTests"),
    .testTarget(
      name: "TarwinPowerPolicyTests",
      dependencies: [
        "TarwinPower", "TarwinPowerPolicy",
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ],
      path: "tests/TarwinPowerPolicyTests"),
    .testTarget(
      name: "TarwinPowerCallsTests",
      dependencies: [
        "TarwinPower", "TarwinPowerCalls",
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ],
      path: "tests/TarwinPowerCallsTests"),
    .testTarget(
      name: "TarwinPowerTests",
      dependencies: [
        "TarwinPower",
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ],
      path: "tests/TarwinPowerTests"),
  ]
)
