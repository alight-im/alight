// swift-tools-version: 6.2
import PackageDescription

#if os(Linux)
let hostDependencies: [Target.Dependency] = [
  "CHostBlockLinux",
  .product(name: "TarwinBlockWire", package: "tarwin-block"),
  .product(name: "TarwinBlockDriver", package: "tarwin-block"),
  .product(name: "TarwinIPC", package: "tarwin-ipc"),
  .product(name: "TarwinDevice", package: "tarwin-device"),
]
let extraTargets: [Target] = [.target(name: "CHostBlockLinux")]
#else
let hostDependencies: [Target.Dependency] = [
  .product(name: "TarwinBlockWire", package: "tarwin-block"),
  .product(name: "TarwinBlockDriver", package: "tarwin-block"),
  .product(name: "TarwinIPC", package: "tarwin-ipc"),
  .product(name: "TarwinDevice", package: "tarwin-device"),
]
let extraTargets: [Target] = []
#endif

let blockTarget: Target = .target(name: "TarwinBlockHosted", dependencies: hostDependencies)

let package = Package(
  name: "TarwinBlockHosted", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinBlockHosted", targets: ["TarwinBlockHosted"])],
  dependencies: [
    .package(path: "../.."), .package(path: "../../qos"),
    .package(path: "../../../tarwin-ipc"), .package(path: "../../../tarwin-device"),
    .package(path: "../../../tarwin-arch-hosted"),
  ],
  targets: [
    blockTarget,
    .testTarget(
      name: "TarwinBlockHostedTests",
      dependencies: [
        "TarwinBlockHosted", .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "TarwinBlockQos", package: "qos"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ], path: "tests/TarwinBlockHostedTests"),
  ] + extraTargets
)
