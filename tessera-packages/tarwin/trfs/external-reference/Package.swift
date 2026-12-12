// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TRFSExternalReference", platforms: [.macOS(.v26)],
  dependencies: [.package(path: "..")],
  targets: [
    .target(
      name: "XrefCrypto",
      linkerSettings: [.linkedLibrary("crypto", .when(platforms: [.linux]))]),
    .testTarget(
      name: "ExternalReferenceTests",
      dependencies: [
        .product(name: "TRFS", package: "trfs"),
        .product(name: "TarwinNetFS", package: "trfs"),
        .product(name: "TarwinFsWire", package: "trfs"),
        .product(name: "TarwinReadOnlyFS", package: "trfs"),
        .product(name: "TarwinVirtioFS", package: "trfs"),
        "XrefCrypto",
      ],
      path: "Tests/ExternalReferenceTests")
  ]
)
