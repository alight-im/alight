// swift-tools-version: 6.0
import PackageDescription

// Backend-independent virtio 1.3 device models for tvmm (Tarwin section
// 24.3). The package is deliberately Foundation-free: every model speaks in
// guest addresses, bytes and queue records so the same device-visible state
// machine can run in the system program, in simulations and in conformance
// tests.
let package = Package(
  name: "TVMMDevices",
  products: [.library(name: "TVMMDevices", targets: ["TVMMDevices"])],
  targets: [
    .target(name: "TVMMDevices"),
    .testTarget(
      name: "TVMMDevicesTests", dependencies: ["TVMMDevices"],
      path: "tests/TVMMDevicesTests"),
  ]
)
