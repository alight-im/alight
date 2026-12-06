// swift-tools-version: 6.0
import PackageDescription

/// Host verification tool for the foundation specification-audit conversion.
///
/// The checker is a Swift package rather than a shell or Python script so the
/// documentation shard follows the repository-wide tool rule. It has no
/// package dependencies and uses only Foundation for file and regular-
/// expression primitives.
let package = Package(
  name: "FoundationSpecAuditVerification",
  products: [
    .executable(name: "verify-foundation-spec-audit", targets: ["FoundationSpecAuditVerification"]),
  ],
  targets: [
    .target(name: "FoundationSpecAuditVerificationCore"),
    .executableTarget(
      name: "FoundationSpecAuditVerification",
      dependencies: ["FoundationSpecAuditVerificationCore"]
    ),
    .testTarget(
      name: "FoundationSpecAuditVerificationTests",
      dependencies: ["FoundationSpecAuditVerificationCore"]
    ),
  ]
)
