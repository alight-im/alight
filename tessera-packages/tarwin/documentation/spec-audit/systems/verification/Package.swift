// swift-tools-version: 6.0
import PackageDescription

/// Host verification tool for the systems specification-audit conversion.
///
/// The checker is a Swift package rather than a shell or Python script so the
/// documentation shard follows the repository-wide tool rule. It has no
/// package dependencies and uses only Foundation for file and regular-
/// expression primitives.
let package = Package(
  name: "SystemsSpecAuditVerification",
  products: [
    .executable(name: "verify-systems-spec-audit", targets: ["SystemsSpecAuditVerification"]),
    .executable(name: "convert-systems-spec-audit", targets: ["SystemsSpecAuditConversion"]),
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
    .testTarget(
      name: "SystemsSpecAuditVerificationTests",
      dependencies: ["SystemsSpecAuditVerificationCore"]
    ),
  ]
)
