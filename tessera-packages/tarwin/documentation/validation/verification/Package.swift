// swift-tools-version: 6.0
import PackageDescription

/// Host verification tool for the Tarwin documentation index and the
/// line-preserving operator-guide conversions.
///
/// The checker is a Swift package rather than a shell or Python script so the
/// documentation shard follows the repository-wide tool rule. It has no
/// package dependencies and uses only Foundation for file and regular-
/// expression primitives.
let package = Package(
  name: "TarwinDocumentationIndexVerification",
  products: [
    .executable(name: "verify-tarwin-documentation-index", targets: ["TarwinDocumentationIndexVerification"]),
  ],
  targets: [
    .target(name: "TarwinDocumentationIndexVerificationCore"),
    .executableTarget(
      name: "TarwinDocumentationIndexVerification",
      dependencies: ["TarwinDocumentationIndexVerificationCore"]
    ),
    .testTarget(
      name: "TarwinDocumentationIndexVerificationTests",
      dependencies: ["TarwinDocumentationIndexVerificationCore"]
    ),
  ]
)
