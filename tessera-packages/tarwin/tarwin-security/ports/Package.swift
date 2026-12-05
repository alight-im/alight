// swift-tools-version: 6.2
import PackageDescription

// The protected-memory hardware of Tarwin.md section 25.2.1 over each
// architecture's own instructions: the per-CPU writable alias on aarch64,
// x64 and rv64, and the supervisor protection key on x64. It is a package of
// its own because it joins TarwinSecurityKernel to the architecture
// packages, which neither side depends on. The sources are freestanding
// kernel code: a hosted build has only the CPU-identity protocol, and
// `check-embedded.sh` compiles the rest for every target.
let package = Package(
  name: "TarwinSecurityPorts",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSecurityPorts", targets: ["TarwinSecurityPorts"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../security-kernel"),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
  ],
  targets: [
    .target(name: "TarwinSecurityPortsAsm", dependencies: []),
    .target(
      name: "TarwinSecurityPorts",
      dependencies: [
        .targetItem(name: "TarwinSecurityPortsAsm", condition: nil),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "security-kernel"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ])
  ],
  swiftLanguageModes: [.v6])
