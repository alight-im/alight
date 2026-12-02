// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "ProbeAnalysis",
  products: [.library(name: "ProbeAnalysis", targets: ["ProbeAnalysis"])],
  dependencies: [.package(path: ".."), .package(path: "../../tarwin-security")],
  targets: [
    .target(
      name: "ProbeAnalysis",
      dependencies: [
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .testTarget(
      name: "ProbeAnalysisTests", dependencies: ["ProbeAnalysis"], path: "tests/ProbeAnalysisTests"),
  ]
)
