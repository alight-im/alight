// swift-tools-version: 6.2
import PackageDescription

// The driver contract's shared events on Tarwin (Ember.md sections 11 and
// 12, read for KMetal by decision GP-062): the fence an exported event is,
// made, signaled and exported through LibTessera's native backend. A package
// of its own so that the contract's core stays free of the kernel's call
// surface.
let package = Package(
  name: "TarwinKMetalFence",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinKMetalFence", targets: ["TarwinKMetalFence"])],
  dependencies: [
    .package(name: "TarwinKMetal", path: ".."),
    .package(name: "TarwinLibTessera", path: "../../../libtessera"),
    .package(name: "LibTesseraTarwin", path: "../../../../libtessera/app/Backend/Tarwin"),
    // Tests only: the kernel's providers for the fence calls.
    .package(name: "TarwinGPU", path: "../.."),
    .package(path: "../../../tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "TarwinKMetalFence",
      dependencies: [
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ]),
    .testTarget(
      name: "TarwinKMetalFenceTests",
      dependencies: [
        "TarwinKMetalFence",
        .product(name: "TarwinKMetal", package: "TarwinKMetal"),
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
  ]
)
