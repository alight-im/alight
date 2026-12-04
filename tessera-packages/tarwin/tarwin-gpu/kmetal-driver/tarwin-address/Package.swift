// swift-tools-version: 6.2
import PackageDescription

// The driver contract's GPU address spaces on Tarwin (Tarwin.md sections
// 13.9 and 22.1 rule 3, decision GP-065): the range the kernel reserves for
// a driver-managed address space in the client's GPU region, taken and given
// back through LibTessera's native backend, with the driver's allocator over
// it. A package of its own so that the contract's core stays free of the
// kernel's call surface.
let package = Package(
  name: "TarwinKMetalAddress",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinKMetalAddress", targets: ["TarwinKMetalAddress"])],
  dependencies: [
    .package(name: "TarwinKMetal", path: ".."),
    .package(name: "TarwinLibTessera", path: "../../../libtessera"),
    .package(name: "LibTesseraTarwin", path: "../../../../libtessera/app/Backend/Tarwin"),
    // Tests only: the kernel's provider for the reservation calls.
    .package(name: "TarwinGPU", path: "../.."),
    .package(path: "../../../tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "TarwinKMetalAddress",
      dependencies: [
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ]),
    .testTarget(
      name: "TarwinKMetalAddressTests",
      dependencies: [
        "TarwinKMetalAddress",
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
  ]
)
