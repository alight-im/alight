// swift-tools-version: 6.0
import PackageDescription

/// Host verification and regeneration tools for the foundation
/// specification-audit conversion.
///
/// The tools are a Swift package rather than shell or Python scripts so the
/// documentation shard follows the repository-wide tool rule. The package has
/// no package dependencies and uses only Foundation for file and regular-
/// expression primitives.
let package = Package(
  name: "FoundationSpecAuditVerification",
  products: [
    .executable(name: "verify-foundation-spec-audit", targets: ["FoundationSpecAuditVerification"]),
    .executable(name: "generate-foundation-spec-audit", targets: ["FoundationSpecAuditGeneration"]),
  ],
  targets: [
    .target(name: "FoundationSpecAuditVerificationCore"),
    .executableTarget(
      name: "FoundationSpecAuditVerification",
      dependencies: ["FoundationSpecAuditVerificationCore"]
    ),
    .executableTarget(
      name: "FoundationSpecAuditGeneration",
      dependencies: ["FoundationSpecAuditVerificationCore"]
    ),
    .testTarget(
      name: "FoundationSpecAuditVerificationTests",
      dependencies: ["FoundationSpecAuditVerificationCore"]
    ),
  ]
)
