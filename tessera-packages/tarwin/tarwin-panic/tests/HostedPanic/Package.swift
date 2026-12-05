// swift-tools-version: 6.2
import PackageDescription

// Section 30 on the hosted machine: the panic package joined to the hosted
// architecture port and its kernel ports, the section 28.4 record writer
// and the section 6.5 slot selector. It is a package of its own so that
// `TarwinPanic` keeps depending on nothing but `kcore`.
let package = Package(
  name: "HostedPanic",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(path: "../.."),
    .package(path: "../../record"),
    .package(path: "../../../kcore"),
    .package(path: "../../../tarwin-arch-hosted"),
    .package(path: "../../../tarwin-trace"),
    .package(path: "../../../tarwin-arch-hosted/kernel-ports"),
    .package(path: "../../../tarwin-boot"),
  ],
  targets: [
    .testTarget(
      name: "HostedPanicTests",
      dependencies: [
        .product(name: "TarwinPanic", package: "tarwin-panic"),
        .product(name: "TarwinPanicRecord", package: "record"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinArchHostedTrace", package: "kernel-ports"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ])
  ],
  swiftLanguageModes: [.v5]
)
