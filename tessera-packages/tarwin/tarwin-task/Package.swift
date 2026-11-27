// swift-tools-version: 6.2
import PackageDescription

var products: [Product] = [
  .library(name: "TarwinTaskProtocol", targets: ["TarwinTaskProtocol"]),
  .library(name: "TarwinTaskCore", targets: ["TarwinTaskCore"]),
]
var targets: [Target] = [
  .target(name: "TarwinTaskProtocol"),
  .target(name: "TarwinTaskCore"),
  .testTarget(name: "TarwinTaskProtocolTests", dependencies: ["TarwinTaskProtocol"]),
  .testTarget(name: "TarwinTaskCoreTests", dependencies: ["TarwinTaskCore"]),
]

#if os(macOS)
products += [
  .library(name: "TarwinTaskTransport", targets: ["TarwinTaskTransport"]),
  .executable(name: "tarwin-task", targets: ["TarwinTaskHost"]),
]
targets += [
  .target(name: "TarwinTaskTransport", dependencies: ["TarwinTaskProtocol"]),
  .target(name: "CTarwinTaskGate"),
  .executableTarget(name: "TarwinTaskHost", dependencies: [
    "TarwinTaskProtocol", "TarwinTaskTransport", "CTarwinTaskGate",
    .product(name: "TarwinGateTransport", package: "HostedGate"),
  ]),
  .executableTarget(
    name: "TaskCheckInExample", dependencies: ["TarwinTaskTransport"],
    path: "Tests/TaskCheckInExample"),
  .testTarget(
    name: "TarwinTaskTransportTests",
    dependencies: ["TarwinTaskTransport", "TarwinTaskHost", "TaskCheckInExample"]),
]
#endif

let package = Package(
  name: "TarwinTaskProtocol",
  platforms: [.macOS(.v26)],
  products: products,
  dependencies: {
    #if os(macOS)
    [.package(name: "HostedGate", path: "../tarwin-syscall/hosted")]
    #else
    []
    #endif
  }(),
  targets: targets
)
