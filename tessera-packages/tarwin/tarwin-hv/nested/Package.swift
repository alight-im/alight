// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinHVNested",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinHVNested", targets: ["TarwinHVNested"])
  ],
  targets: [
    .target(name: "TarwinHVNested"),
    .testTarget(name: "TarwinHVNestedTests", dependencies: ["TarwinHVNested"]),
  ]
)
