// swift-tools-version: 6.2
import PackageDescription

// The kernel's boot-time service machinery (Tarwin sections 6.1, 9.4, 11.2
// and 16.4): the registration and discovery of the services the kernel itself
// starts before any Launcher or broker exists, and the privileged startup
// write that gives each new process the one message its bootstrap channel
// ever carries. It is a package of its own because it joins IPC's wire and
// storage primitives to a boot composition that tarwin-ipc and its kernel
// join do not depend on.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinIPCServices", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinIPCServices", targets: ["TarwinIPCServices"])],
  dependencies: [
    .package(name: "TarwinIPC", path: ".."),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinIPCServices",
      dependencies: [
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinIPCChannels", package: "TarwinIPC"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinIPCServicesTests",
      dependencies: [
        "TarwinIPCServices",
        .product(name: "TarwinIPC", package: "TarwinIPC"),
        .product(name: "TarwinIPCChannels", package: "TarwinIPC"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ]),
  ])
