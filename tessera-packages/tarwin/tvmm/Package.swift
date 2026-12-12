// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TVMM",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TVMM", targets: ["TVMM"]),
    .library(name: "AndroidAgent", targets: ["AndroidAgent"]),
    .executable(name: "tvmm", targets: ["tvmm-cli"]),
  ],
  dependencies: [
    .package(path: "../kcore"), .package(path: "../tarwin-boot"),
    .package(path: "../tarwin-syscall"), .package(path: "../tarboot"),
    .package(path: "../tarwin-image"),
    // Test-only parity with the guest driver's independent control-wire
    // encoder; the device-model library itself does not depend on it.
    .package(path: "../drivers/virtio"),
  ],
  targets: [
    .target(name: "AndroidWire"),
    .target(name: "AndroidAgent", dependencies: ["AndroidWire"]),
    .target(
      name: "TVMM",
      dependencies: [
        "AndroidWire", .product(name: "TarwinBoot", package: "tarwin-boot"),
        // The train's call numbers and register-word types for the §23.3
        // calls; no kernel code is linked.
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    // Hosted-side support: the `tvmm run` argument contract and the
    // cloud-init seed builder. Kept out of TVMM so the device models stay
    // Foundation-free for the kernel profile.
    .target(name: "TVMMHost"),
    // A Tessera guest's direct boot: the kernel image placed and relocated
    // by tarboot's loader, and the machine's extents laid out around it.
    .target(
      name: "TVMMTarwin",
      dependencies: [
        "TVMM", .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
      ]),
    // tvmm on a Linux host: the §23.3 call gate answered by KVM, and the
    // embedder that gives the machine runtime memory, threads and devices.
    .target(
      name: "TVMMLinux",
      dependencies: [
        "TVMM", "TVMMHost", "TVMMTarwin", .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    // A target or source directory named exactly `tvmm` collides with the
    // TVMM library module on case-insensitive filesystems. Keep the shipped
    // executable product named tvmm while its module is tvmm-cli.
    .executableTarget(
      name: "tvmm-cli", dependencies: ["TVMMHost", "TVMMLinux"], path: "Sources/tvmm-cli"),
    .testTarget(
      name: "TVMMTests",
      dependencies: [
        "TVMM", "AndroidAgent", "AndroidWire", "TVMMHost", "TVMMLinux", "TVMMTarwin",
        .product(name: "VirtioGuest", package: "virtio"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ],
      path: "tests/TVMMTests"),
  ]
)
