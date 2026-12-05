// swift-tools-version: 6.2
import PackageDescription

// Hosted conformance execution (Tarwin.md section 34, TarwinHosted.md HS-017):
// the kernel conformance suites run natively against `TarwinArchHostedMachine`,
// through the port conformances of `kernel-ports`, driving each kernel
// package's own production code on the machine's virtual CPUs. The evidence is
// development evidence only: hosted runs never satisfy the aarch64, x64 and
// rv64 results section 1.4 requires, and the emitted rows name the
// `tarwin-hosted` system so no acceptance checker can take them for native
// ones.
let package = Package(
  name: "TarwinHostedConformance",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "HostedConformance", targets: ["HostedConformance"]),
    .executable(name: "tarwin-hosted-conformance", targets: ["tarwin-hosted-conformance"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(path: "../kernel-ports"),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-device"),
    .package(name: "TarwinDeviceKernel", path: "../../tarwin-device/kernel"),
    .package(name: "TarwinDeviceRestartPaths", path: "../../tarwin-device/restart-paths"),
    .package(path: "../../tarwin-block"),
    .package(path: "../../tarwin-net"),
    .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-mm"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-panic"),
    .package(name: "TarwinPanicRecord", path: "../../tarwin-panic/record"),
    .package(path: "../../tarwin-power"),
    .package(path: "../../tarwin-sched"),
    .package(path: "../../tarwin-security"),
    .package(name: "TarwinSecurityKernel", path: "../../tarwin-security/security-kernel"),
    .package(name: "TarwinAttest", path: "../../tarwin-security/attest"),
    .package(name: "Tarboot", path: "../../tarboot"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-time"),
    .package(path: "../../tarwin-trace"),
    .package(path: "../../tarwin-update"),
    .package(path: "../../tarwin-image"),
  ],
  targets: [
    .target(
      name: "HostedConformance",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinArchHostedBoot", package: "kernel-ports"),
        .product(name: "TarwinArchHostedDevice", package: "kernel-ports"),
        .product(name: "TarwinArchHostedSched", package: "kernel-ports"),
        .product(name: "TarwinArchHostedSecurity", package: "kernel-ports"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinFirmware", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinDeviceRestartPaths", package: "TarwinDeviceRestartPaths"),
        .product(name: "TarwinIoCompletion", package: "tarwin-device"),
        .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinNet", package: "tarwin-net"),
        .product(name: "TarwinNetWire", package: "tarwin-net"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinPanic", package: "tarwin-panic"),
        .product(name: "TarwinPanicRecord", package: "TarwinPanicRecord"),
        .product(name: "TarwinArchHostedTrace", package: "kernel-ports"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerHosted", package: "tarwin-power"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityService", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
        .product(name: "TarwinAttest", package: "TarwinAttest"),
        .product(name: "TarwinAttestService", package: "TarwinAttest"),
        .product(name: "Tarboot", package: "Tarboot"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TarwinUpdateAuthority", package: "tarwin-update"),
        .product(name: "TarwinUpdateHosted", package: "tarwin-update"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinImageLink", package: "tarwin-image"),
        .product(name: "TarbootSet", package: "Tarboot"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .executableTarget(
      name: "tarwin-hosted-conformance",
      dependencies: ["HostedConformance"]),
    .testTarget(
      name: "HostedConformanceTests",
      dependencies: [
        "HostedConformance",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
  ],
  swiftLanguageModes: [.v6])
