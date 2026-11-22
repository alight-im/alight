// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "ProbeAnalysis",
  products: [
    .library(name: "ProbeAnalysis", targets: ["ProbeAnalysis"]),
    .library(name: "ProbeFrontend", targets: ["ProbeFrontend"]),
    .library(name: "ProbeLink", targets: ["ProbeLink"]),
  ],
  dependencies: [.package(path: ".."), .package(path: "../../tarwin-security")],
  targets: [
    .target(
      name: "ProbeAnalysis",
      dependencies: [
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .target(
      name: "ProbeFrontend",
      dependencies: [
        "ProbeAnalysis",
        .product(name: "TarwinProbe", package: "tarwin-probe"),
      ]),
    .target(
      name: "ProbeLink",
      dependencies: [.product(name: "TarwinProbe", package: "tarwin-probe")]),
    .testTarget(
      name: "ProbeLinkTests",
      dependencies: [
        "ProbeLink", "ProbeFrontend", "ProbeAnalysis",
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
      ],
      path: "tests/ProbeLinkTests"),
    .testTarget(
      name: "ProbeFrontendTests", dependencies: ["ProbeFrontend"],
      path: "tests/ProbeFrontendTests", exclude: ["Fixtures"]),
    .testTarget(
      name: "ProbeAnalysisTests", dependencies: ["ProbeAnalysis"], path: "tests/ProbeAnalysisTests"),
  ]
)
