// swift-tools-version: 6.0
import PackageDescription

/// Host verification tools for the systems specification-audit conversion.
///
/// The verification tools form a Swift package rather than shell or Python
/// scripts so the documentation shard follows the repository-wide tool rule.
/// It has no package dependencies and uses only Foundation for file and regular-
/// expression primitives.
let package = Package(
  name: "SystemsSpecAuditVerification",
  products: [
    .executable(name: "verify-systems-spec-audit", targets: ["SystemsSpecAuditVerification"]),
    .executable(name: "convert-systems-spec-audit", targets: ["SystemsSpecAuditConversion"]),
    .executable(name: "validate-systems-spec-audit", targets: ["SystemsSpecAuditValidation"]),
  ],
  targets: [
    .target(name: "SystemsSpecAuditVerificationCore"),
    .executableTarget(
      name: "SystemsSpecAuditVerification",
      dependencies: ["SystemsSpecAuditVerificationCore"]
    ),
    .executableTarget(
      name: "SystemsSpecAuditConversion",
      dependencies: ["SystemsSpecAuditVerificationCore"]
    ),
    .executableTarget(
      name: "SystemsSpecAuditValidation",
      dependencies: ["SystemsSpecAuditVerificationCore"]
    ),
    .testTarget(
      name: "SystemsSpecAuditVerificationTests",
      dependencies: ["SystemsSpecAuditVerificationCore"]
    ),
  ]
)
