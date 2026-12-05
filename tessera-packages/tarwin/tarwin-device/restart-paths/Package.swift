// swift-tools-version: 6.2
import PackageDescription

// Transparent driver restart joined to the kernel's data paths (Tarwin
// section 19.6): the block layer's queues, the network stack's interface
// queues and the display/audio/input stream services behind each IOMMU
// group, as the restart table of tarwin-device/kernel asks for them. It is
// a package of its own because tarwin-block and tarwin-net are above
// tarwin-device.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinDeviceRestartPaths", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinDeviceRestartPaths", targets: ["TarwinDeviceRestartPaths"])
  ],
  dependencies: [
    .package(name: "TarwinDevice", path: ".."),
    .package(name: "TarwinDeviceKernel", path: "../kernel"),
    .package(name: "TarwinBlock", path: "../../tarwin-block"),
    .package(name: "TarwinNet", path: "../../tarwin-net"),
    .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-sync"),
  ],
  targets: [
    .target(
      name: "TarwinDeviceRestartPaths",
      dependencies: [
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinBlock", package: "TarwinBlock"),
        .product(name: "TarwinNet", package: "TarwinNet"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinDeviceRestartPathsTests",
      dependencies: [
        "TarwinDeviceRestartPaths",
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinBlock", package: "TarwinBlock"),
        .product(name: "TarwinBlockWire", package: "TarwinBlock"),
        .product(name: "TarwinNet", package: "TarwinNet"),
        .product(name: "TarwinNetWire", package: "TarwinNet"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
      ]),
  ])
