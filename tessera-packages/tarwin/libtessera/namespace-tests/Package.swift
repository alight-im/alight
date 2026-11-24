// swift-tools-version: 6.2
import PackageDescription

// LibTessera's namespace and file calls (Tarwin.md section 31, the Namespace
// row) run against the kernel's own Node, File and Watch objects over a
// mounted TRFS volume. These tests are a package of their own because the
// kernel's file objects live in a package whose directory name, `kernel`,
// is also the directory name of the IPC kernel package the other LibTessera
// tests use, and one package graph holds one package per directory name.
let package = Package(
  name: "LibTesseraNamespaceTests",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(name: "TarwinLibTessera", path: ".."),
    .package(name: "TRFS", path: "../../trfs"),
    .package(name: "TRFSKernel", path: "../../trfs/kernel"),
    .package(path: "../../tarwin-syscall"),
    .package(name: "TarwinProviders", path: "../../tarwin-syscall/providers"),
    .package(name: "TarwinDevice", path: "../../tarwin-device"),
    .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-sync"),
    .package(name: "LibTesseraTarwin", path: "../../../libtessera/app/Backend/Tarwin"),
  ],
  targets: [
    .testTarget(
      name: "LibTesseraNamespaceTests",
      dependencies: [
        .product(name: "LibTesseraNative", package: "TarwinLibTessera"),
        .product(name: "TRFS", package: "TRFS"),
        .product(name: "TRFSKernel", package: "TRFSKernel"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ])
  ])
