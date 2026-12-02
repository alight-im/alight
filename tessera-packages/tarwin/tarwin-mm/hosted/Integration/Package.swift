// swift-tools-version: 6.2
import PackageDescription

var testDependencies: [Target.Dependency] = [
  .product(name: "TarwinMMHosted", package: "TarwinMMHosted"),
  .product(name: "TarwinArchHosted", package: "tarwin-arch-hosted"),
  .product(name: "TarwinTaskProtocol", package: "tarwin-task"),
  .product(name: "TarwinTaskTransport", package: "tarwin-task"),
  .product(name: "TRFSHosted", package: "trfs-hosted"),
]
#if os(macOS)
// The sandboxed end-to-end pager test spawns the macOS task host executable.
// Keeping that product out of the Linux dependency list lets the portable
// pager tests in this package build and run there.
testDependencies.append(.product(name: "tarwin-task", package: "tarwin-task"))
testDependencies.append(.product(name: "TarwindKernel", package: "tarwin-hosted"))
#endif

let package = Package(
  name: "HostedPagerIntegration",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(name: "TarwinMMHosted", path: "../TarwinMMHosted"),
    .package(path: "../../../tarwin-task"),
    .package(path: "../../../tarwin-arch-hosted"),
    .package(path: "../../../trfs/hosted/trfs-hosted"),
    .package(path: "../../../../tessera/build/tarwin-hosted"),
  ],
  targets: [
    .testTarget(name: "HostedPagerIntegrationTests", dependencies: testDependencies),
  ]
)
