// swift-tools-version: 6.2
import PackageDescription

// Tarwin section 6.7 on x64: the kernel reads the firmware's processor
// inventory from the static ACPI tables, which the boot information block
// reaches through the RSDP it carries. A package of its own, beside the
// kernel composition, so the table walk is host-tested and compiled for the
// kernel profile the way the composition compiles it (decision IM-050).
let package = Package(
  name: "TarwinKernelFirmware",
  platforms: [.macOS("26.0")],
  products: [.library(name: "TarwinKernelFirmware", targets: ["TarwinKernelFirmware"])],
  dependencies: [
    .package(path: "../../../../tarwin/kcore"),
    .package(path: "../../../../tarwin/tarwin-boot"),
  ],
  targets: [
    .target(
      name: "TarwinKernelFirmware",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinKernelFirmwareTests",
      dependencies: [
        "TarwinKernelFirmware",
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
  ]
)
