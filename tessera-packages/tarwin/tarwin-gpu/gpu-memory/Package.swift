// swift-tools-version: 6.2
import PackageDescription

// The GPU package's memory over the kernel's memory manager (Tarwin section
// 22.2): the word a fence's timeline value lives in, pinned in a Memory
// object of `TarwinMM`, the machine composition that answers the fence
// hooks with that pin table and the donation table, the machine-random draw
// behind GPU address placement, and a shared-virtual GPU address space over
// the process's own mappings (section 22.1 rule 3). It is a package of its
// own because tarwin-gpu and its kernel join do not depend on the memory
// manager or machine randomness.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinGPUMemory", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinGPUMemory", targets: ["TarwinGPUMemory"]),
    .library(name: "TarwinGPUMemoryKernel", targets: ["TarwinGPUMemoryKernel"]),
  ],
  dependencies: [
    .package(name: "TarwinGPUDonation", path: "../gpu-donation"),
    .package(name: "TarwinGPUKernel", path: "../gpu-kernel"),
    .package(name: "TarwinMM", path: "../../tarwin-mm"),
    .package(name: "TarwinMemoryKernel", path: "../../tarwin-mm/memory-kernel"),
    .package(name: "TarwinMMVirt", path: "../../tarwin-mm/virt"),
    .package(name: "TarwinRandom", path: "../../tarwin-security/random"),
    .package(name: "TarwinWaitDonation", path: "../../tarwin-syscall/wait-donation"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "TarwinSyscall", path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-sched"),
    .package(path: "../../tarwin-sync"),
    .package(name: "tarwin-gpu", path: ".."),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-device/kernel"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinGPUMemory",
      dependencies: [
        .product(name: "TarwinGPUDonation", package: "TarwinGPUDonation"),
        .product(name: "TarwinGPUKernel", package: "TarwinGPUKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinKernelRandom", package: "TarwinRandom"),
        .product(name: "TarwinRandomCore", package: "TarwinRandom"),
        .product(name: "TarwinWaitDonation", package: "TarwinWaitDonation"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "kernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinGPUMemoryKernel",
      dependencies: [
        "TarwinGPUMemory",
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinGPUMemoryKernelTests",
      dependencies: [
        "TarwinGPUMemoryKernel",
        "TarwinGPUMemory",
        .product(name: "TarwinMemoryKernel", package: "TarwinMemoryKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
      ]),
    .testTarget(
      name: "TarwinGPUMemoryTests",
      dependencies: [
        "TarwinGPUMemory",
        .product(name: "TarwinGPUDonation", package: "TarwinGPUDonation"),
        .product(name: "TarwinGPUKernel", package: "TarwinGPUKernel"),
        .product(name: "TarwinMM", package: "TarwinMM"),
        .product(name: "TarwinKernelRandom", package: "TarwinRandom"),
        .product(name: "TarwinRandomCore", package: "TarwinRandom"),
        .product(name: "TarwinWaitDonation", package: "TarwinWaitDonation"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "kernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
      ]),
  ])
