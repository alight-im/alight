// swift-tools-version: 6.2
import PackageDescription

// The kernel's protected data (Tarwin.md section 25.2) and random service
// (section 31) on the hosted machine: TarwinSecurityKernel's protected data
// over the hosted port's protected pages, and KernelRandom over the hosted
// machine's checked entropy instruction.
let package = Package(
  name: "TarwinSecurityHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSecurityHosted", targets: ["TarwinSecurityHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(name: "TarwinSecurityKernel", path: "../security-kernel"),
    .package(name: "TarwinRandom", path: "../random"),
    .package(path: "../../tarwin-arch-hosted"),
    .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSecurityHosted",
      dependencies: [
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinKernelRandom", package: "TarwinRandom"),
        .product(name: "TarwinRandomCalls", package: "TarwinRandom"),
        .product(name: "TarwinRandomCore", package: "TarwinRandom"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(
      name: "TarwinSecurityHostedTests",
      dependencies: [
        "TarwinSecurityHosted",
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinRandomCalls", package: "TarwinRandom"),
        .product(name: "TarwinRandomCore", package: "TarwinRandom"),
      ]),
  ],
  swiftLanguageModes: [.v6])
