// swift-tools-version: 6.2
import PackageDescription

// The kernel's protected data (Tarwin.md section 25.2) as one composed
// owner: the record tables of TarwinSecurity over an architecture's
// protected pages, changed only through the gated writer. It is a package of
// its own because it needs kcore's locks, which TarwinSecurity does not
// depend on.
let package = Package(
  name: "TarwinSecurityKernel",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSecurityKernel", targets: ["TarwinSecurityKernel"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSecurityKernel",
      dependencies: [
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(
      name: "TarwinSecurityKernelTests",
      dependencies: ["TarwinSecurityKernel", .product(name: "KCore", package: "kcore")]),
  ],
  swiftLanguageModes: [.v6])
