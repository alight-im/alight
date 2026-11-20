// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinW0Verify", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinW0Verify", targets: ["TarwinW0Verify"])],
  dependencies: [
    .package(name: "TarwinLoader", path: ".."), .package(path: "../../kcore"),
    .package(path: "../../tarboot"), .package(path: "../../tarwin-boot"),
  ],
  targets: [
    .target(
      name: "TarwinW0Verify",
      dependencies: [
        "TarwinLoader", .product(name: "Tarboot", package: "tarboot"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .testTarget(
      name: "TarwinW0Tests", dependencies: [
        "TarwinW0Verify", .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ],
      resources: [
        .copy("acvp-43.json"), .copy("SignedAArch64"), .copy("SignedX64"), .copy("RSAChain.json"), .copy("RSAMatrix.json"), .copy("RSAPSSVector.json"), .copy("RSA8192Chain.json"), .copy("ECDSAMatrix.json"), .copy("MixedChain.json"), .copy("InteropW1"),
        .copy("SystemRootCorpus"),
      ],
      linkerSettings: [.linkedLibrary("crypto", .when(platforms: [.linux]))]),
  ])
