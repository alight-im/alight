// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinProbeEmbeddedCheck",
  platforms: [.macOS("26.0")],
  targets: [
    .executableTarget(
      name: "tarwin-probe-embedded-check",
      path: "Sources/TarwinProbeEmbeddedCheck")
  ]
)
