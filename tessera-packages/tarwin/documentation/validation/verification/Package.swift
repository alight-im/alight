// swift-tools-version: 6.0
import PackageDescription

/// Host verification and conversion tools for the Tarwin documentation index
/// and the line-preserving operator-guide conversions.
///
/// The checker and converter are a Swift package rather than shell or Python
/// scripts so the documentation shard follows the repository-wide tool rule.
/// The package has no dependencies and uses only Foundation for file and
/// regular-expression primitives.
let package = Package(
  name: "TarwinDocumentationIndexVerification",
  products: [
    .executable(name: "verify-tarwin-documentation-index", targets: ["TarwinDocumentationIndexVerification"]),
    .executable(name: "convert-tarwin-operator-page", targets: ["TarwinDocumentationConversion"]),
    .executable(name: "repair-tarwin-operator-conversions", targets: ["TarwinDocumentationRepair"]),
  ],
  targets: [
    .target(name: "TarwinDocumentationIndexVerificationCore"),
    .executableTarget(
      name: "TarwinDocumentationIndexVerification",
      dependencies: ["TarwinDocumentationIndexVerificationCore"]
    ),
    .executableTarget(
      name: "TarwinDocumentationConversion",
      dependencies: ["TarwinDocumentationIndexVerificationCore"]
    ),
    .executableTarget(
      name: "TarwinDocumentationRepair",
      dependencies: ["TarwinDocumentationIndexVerificationCore"]
    ),
    .testTarget(
      name: "TarwinDocumentationIndexVerificationTests",
      dependencies: ["TarwinDocumentationIndexVerificationCore"]
    ),
  ]
)
