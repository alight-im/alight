// swift-tools-version: 6.2
import PackageDescription

// Ember's shared events on Tarwin (Ember.md sections 11 and 12): the fence
// an exported event is, made, signaled and exported through LibTessera's
// native backend. A package of its own so that Ember's core stays free of
// the kernel's call surface.
let package = Package(
  name: "EmberTarwin",
  platforms: [.macOS(.v26)],
  products: [.library(name: "EmberTarwin", targets: ["EmberTarwin"])],
  dependencies: [
    .package(name: "Ember", path: ".."),
    .package(name: "TarwinLibTessera", path: "../../tarwin/libtessera"),
    .package(name: "LibTesseraTarwin", path: "../../libtessera/app/Backend/Tarwin"),
    // Tests only: the kernel's providers for the fence calls.
    .package(name: "TarwinGPU", path: "../../tarwin/tarwin-gpu"),
    .package(path: "../../tarwin/tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "EmberTarwin",
      dependencies: [
        .product(name: "Ember", package: "Ember"),
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ]),
    .testTarget(
      name: "EmberTarwinTests",
      dependencies: [
        "EmberTarwin",
        .product(name: "Ember", package: "Ember"),
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
  ]
)
