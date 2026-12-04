// swift-tools-version: 6.2
import PackageDescription

// DeviceKit-manager-side driver restart machinery (Tarwin section 19.6 and
// DeviceKit section 8.5): exact lease isolation, containment/restart
// orchestration, and the crash-safe restart-state handoff region. The kernel
// sequencer remains in tarwin-device/kernel and the kernel data paths in
// restart-paths; this package is the user-space manager/driver boundary that
// decides when a replacement may receive the isolated group and what state
// survives to it.
let package = Package(
  name: "TarwinDeviceRestart",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinDeviceRestart", targets: ["TarwinDeviceRestart"])
  ],
  dependencies: [
    .package(name: "TarwinDevice", path: "..")
  ],
  targets: [
    .target(
      name: "TarwinDeviceRestart",
      dependencies: [
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinDeviceKit", package: "TarwinDevice"),
      ]),
    .testTarget(
      name: "TarwinDeviceRestartTests",
      dependencies: [
        "TarwinDeviceRestart",
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinDeviceKit", package: "TarwinDevice"),
      ]),
  ])
