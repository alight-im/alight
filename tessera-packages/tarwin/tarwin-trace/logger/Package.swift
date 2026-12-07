// swift-tools-version: 6.2
import PackageDescription

// The service-side core of Tarwin logging (Tarwin section 28.1 and
// LibTessera section 20.1): fair draining of the kernel and user log rings,
// privacy at the persistence boundary, Fault capture ordering and the bounded
// kernel-text history. It is separate from the kernel packages because it is
// service code and composes the kernel-owned TarwinDiagnosticsKernel wire
// with TarwinTrace's canonical kernel ring consumer.
let package = Package(
  name: "TarwinLogger", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinLogger", targets: ["TarwinLogger"])],
  dependencies: [
    .package(name: "TarwinTrace", path: ".."),
    .package(name: "TarwinDiagnosticsKernel", path: "../../tarwin-syscall/diagnostics"),
  ],
  targets: [
    .target(
      name: "TarwinLogger",
      dependencies: [
        .product(name: "TarwinTrace", package: "TarwinTrace"),
        .product(name: "TarwinDiagnosticsKernel", package: "TarwinDiagnosticsKernel"),
      ]),
    .testTarget(
      name: "TarwinLoggerTests",
      dependencies: [
        "TarwinLogger",
        .product(name: "TarwinTrace", package: "TarwinTrace"),
        .product(name: "TarwinDiagnosticsKernel", package: "TarwinDiagnosticsKernel"),
      ],
      path: "tests/TarwinLoggerTests"),
  ])
