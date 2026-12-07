// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TRFS", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinFsWire", targets: ["TarwinFsWire"]),
    .library(name: "TarwinFAT", targets: ["TarwinFAT"]),
    .library(name: "TarwinExFAT", targets: ["TarwinExFAT"]),
    .library(name: "TarwinArchive", targets: ["TarwinArchive"]),
    .library(name: "TarwinReadOnlyFS", targets: ["TarwinReadOnlyFS"]),
    .library(name: "TarwinNetFS", targets: ["TarwinNetFS"]),
    .library(name: "TarwinVirtioNineP", targets: ["TarwinVirtioNineP"]),
    .library(name: "TarwinVirtioFS", targets: ["TarwinVirtioFS"]),
    .library(name: "TRFS", targets: ["TRFS"]),
    .library(name: "TRFSBlock", targets: ["TRFSBlock"]),
    .library(name: "TRFSCpuAes", targets: ["TRFSCpuAes"]),
    .library(name: "TRFSKeys", targets: ["TRFSKeys"]),
  ],
  dependencies: [
    .package(path: "../tarwin-ipc"), .package(path: "../tarwin-mm"),
    .package(path: "../tarwin-device"), .package(path: "../tarwin-object"),
    .package(path: "../tarwin-syscall"), .package(path: "../tarwin-block"),
    .package(name: "TarwinBlockQos", path: "../tarwin-block/qos"),
    .package(path: "../tarwin-security"),
    .package(name: "VirtioGuest", path: "../drivers/virtio"),
  ],
  targets: [
    .target(
      name: "TarwinReadOnlyFS",
      dependencies: ["TarwinFsWire", .product(name: "TarwinIPC", package: "tarwin-ipc")]),
    .target(name: "TarwinFAT", dependencies: ["TarwinReadOnlyFS", "TarwinFsWire"]),
    .target(name: "TarwinExFAT", dependencies: ["TarwinReadOnlyFS", "TarwinFsWire"]),
    .target(name: "TarwinArchive", dependencies: ["TarwinReadOnlyFS"]),
    .target(name: "TarwinNetFS", dependencies: ["TarwinReadOnlyFS", "TarwinFsWire"]),
    .target(
      name: "TarwinVirtioNineP",
      dependencies: [
        "TarwinNetFS", .product(name: "VirtioGuest", package: "VirtioGuest"),
      ]),
    .target(
      name: "TarwinVirtioFS",
      dependencies: [
        "TarwinReadOnlyFS", "TarwinFsWire",
        .product(name: "VirtioGuest", package: "VirtioGuest"),
      ]),
    .testTarget(
      name: "NetFSTests",
      dependencies: [
        "TarwinNetFS", "TarwinVirtioNineP", "TarwinReadOnlyFS", "TarwinFsWire",
      ], path: "tests/NetFSTests"),
    .testTarget(
      name: "VirtioFSTests",
      dependencies: [
        "TarwinVirtioFS", "TarwinReadOnlyFS", "TarwinFsWire",
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "VirtioGuest", package: "VirtioGuest"),
      ], path: "tests/VirtioFSTests"),
    .testTarget(
      name: "FATTests",
      dependencies: [
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        "TarwinFAT", "TarwinExFAT", "TarwinArchive", "TarwinReadOnlyFS", "TRFS", "TarwinFsWire",
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
      ], path: "tests/FATTests"),
    .target(
      name: "TarwinFsWire", dependencies: [.product(name: "TarwinIPC", package: "tarwin-ipc")]),
    .target(
      name: "TRFS",
      dependencies: [
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        "TarwinFsWire", .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ], swiftSettings: [.strictMemorySafety()]),
    .target(name: "TRFSAesAsm"),
    .target(
      name: "TRFSCpuAes", dependencies: ["TRFS", "TRFSAesAsm"],
      swiftSettings: [.enableExperimentalFeature("Extern"), .strictMemorySafety()]),
    .target(
      name: "TRFSKeys",
      dependencies: [
        "TRFS", "TRFSCpuAes", .product(name: "TarwinSecurity", package: "tarwin-security"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TRFSKeysTests",
      dependencies: [
        "TRFSKeys", "TRFS", "TRFSCpuAes",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ], path: "tests/TRFSKeysTests"),
    .target(
      name: "TRFSBlock",
      dependencies: [
        "TRFS", .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TRFSBlockTests",
      dependencies: [
        "TRFSBlock", "TRFS", .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinBlockQos", package: "TarwinBlockQos"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/TRFSBlockTests"),
    .testTarget(
      name: "TRFSTests",
      dependencies: [
        "TRFS", "TRFSCpuAes", "TarwinFsWire",
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ], path: "tests/TRFSTests"),
  ]
)
