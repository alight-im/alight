// swift-tools-version: 6.4
import PackageDescription

/// Kten's release version. CI releases it when it names the current
/// release week (RELEASES.md).
let version: String = "26.12.1"

let package = Package(
  name: "Kten",
  platforms: [.iOS(.v16), .macOS(.v26)],
  products: [.library(name: "Kten", targets: ["Kten"])],
  targets: [
    .target(name: "Kten"),
    .testTarget(name: "KtenTests", dependencies: ["Kten"]),
    .executableTarget(name: "kten-benchmark", dependencies: ["Kten"]),
  ],
  swiftLanguageModes: [.v6]
)
