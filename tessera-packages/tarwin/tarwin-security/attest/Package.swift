// swift-tools-version: 6.2
import PackageDescription

// Attestation and measured-boot verification (Tarwin.md sections 6.4, 25.5
// and 25.6). This package joins the layer-1 boot measurement evidence reader
// to the layer-3 security measurement model. It is a package of its own so
// the allocation-free kernel attestation state does not make TarwinSecurity's
// core depend on the boot package.
let package = Package(
  name: "TarwinAttest",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinAttest", targets: ["TarwinAttest"]),
    .library(name: "TarwinAttestService", targets: ["TarwinAttestService"]),
  ],
  dependencies: [
    .package(name: "TarwinSecurity", path: ".."),
    .package(name: "TarwinBoot", path: "../../tarwin-boot"),
    .package(name: "KCore", path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinAttest",
      dependencies: [
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinSecurityService", package: "TarwinSecurity"),
        .product(name: "TarwinBoot", package: "TarwinBoot"),
        .product(name: "KCore", package: "KCore"),
      ]),
    .target(
      name: "TarwinAttestService",
      dependencies: [
        "TarwinAttest",
        .product(name: "TarwinBoot", package: "TarwinBoot"),
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinSecurityService", package: "TarwinSecurity"),
      ]),
    .testTarget(
      name: "TarwinAttestTests",
      dependencies: [
        "TarwinAttest",
        "TarwinAttestService",
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinSecurityService", package: "TarwinSecurity"),
        .product(name: "TarwinBoot", package: "TarwinBoot"),
      ]),
  ],
  swiftLanguageModes: [.v6])
