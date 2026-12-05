// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinHVNested",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinHVNested", targets: ["TarwinHVNested"])
  ],
  dependencies: [
    // Tests only: the hosted machine is the hardware model of the same
    // instruction set the nested engine interprets. No product here depends
    // on it.
    .package(path: "../../tarwin-arch-hosted")
  ],
  targets: [
    .target(name: "TarwinHVNested"),
    .testTarget(
      name: "TarwinHVNestedTests",
      dependencies: [
        "TarwinHVNested", .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
  ]
)
