// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinSyscall",
  products: [
    .library(name: "TarwinABI", targets: ["TarwinABI"]),
    .library(name: "TarwinSyscall", targets: ["TarwinSyscall"]),
    .executable(name: "call-index", targets: ["CallIndex"]),
    .executable(name: "syscall-fuzz", targets: ["syscall-fuzz"]),
  ],
  targets: [
    .target(name: "TarwinABI"), .target(name: "TarwinSyscall", dependencies: ["TarwinABI"]),
    .target(name: "TarwinSyscallFuzz", dependencies: ["TarwinSyscall"]),
    .executableTarget(name: "CallIndex"),
    .executableTarget(name: "syscall-fuzz", dependencies: ["TarwinSyscallFuzz"]),
    .testTarget(
      name: "TarwinSyscallTests", dependencies: ["TarwinSyscall"], path: "tests/TarwinSyscallTests"),
    .testTarget(name: "CallIndexTests", dependencies: ["CallIndex"], path: "tests/CallIndexTests"),
    .testTarget(
      name: "SyscallFuzzTests", dependencies: ["TarwinSyscallFuzz"], path: "tests/SyscallFuzzTests"),
  ])
