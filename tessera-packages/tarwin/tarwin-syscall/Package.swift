// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinSyscall", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinABI", targets: ["TarwinABI"]),
    .library(name: "TarwinSyscall", targets: ["TarwinSyscall"]),
    .executable(name: "call-index", targets: ["CallIndex"]),
    .executable(name: "syscall-fuzz", targets: ["syscall-fuzz"]),
  ],
  targets: [
    // Tarwin section 8.1 rule 1: every unsafe construct of the kernel modules
    // is written `unsafe` (decision EX-131); tests/check-kernel-profile.sh
    // refuses a warning.
    .target(name: "TarwinABI", swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinSyscall", dependencies: ["TarwinABI"],
      swiftSettings: [.strictMemorySafety()]),
    .target(name: "TarwinSyscallFuzz", dependencies: ["TarwinSyscall"]),
    .executableTarget(name: "CallIndex"),
    .executableTarget(name: "syscall-fuzz", dependencies: ["TarwinSyscallFuzz"]),
    .testTarget(
      name: "TarwinSyscallTests", dependencies: ["TarwinSyscall"], path: "tests/TarwinSyscallTests"),
    .testTarget(name: "CallIndexTests", dependencies: ["CallIndex"], path: "tests/CallIndexTests"),
    .testTarget(
      name: "SyscallFuzzTests", dependencies: ["TarwinSyscallFuzz"], path: "tests/SyscallFuzzTests"),
  ])
