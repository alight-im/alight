import TarbootSet
import TarwinImage

// Composition of one complete TIRA boot-set artifact (Tarwin §6.3). The
// archive packer proves the container, fixed inventory, configuration and
// member digests; this composition then proves every native image role with
// the independent artifact verifier before the archive may leave the tool.
// Production composition also requires each native image to carry its hybrid
// signature structure and proof. Verification deliberately does not enroll a
// chain or authenticate the archive's detached TSG1 signature: those remain
// release-policy steps outside the bytes being composed.

/// Why boot-set composition cannot produce an artifact.
public enum BootSetCompositionRejection: Error, Equatable, Sendable {
  /// The TIRA producer refused the member set or canonical configuration.
  case archive(BootSetArchiveError)
  /// The packed archive failed the same inventory and native-image proof the
  /// standalone verifier reports.
  case verification(BootSetVerificationRejection)
  /// Production composition was asked for signed native images and this
  /// member carries no valid hybrid signature proof.
  case unsignedImage(String)
  /// A member file was not a readable regular file of the size its metadata
  /// first reported while the file-backed producer streamed it.
  case memberUnreadable(file: String, archivePath: String)
  /// The file-backed archive could not be written, flushed, validated or
  /// installed at its destination. No partial archive is left behind.
  case archiveUnwritable(String)
  /// Atomic replacement of a file-backed archive succeeded, but syncing the
  /// containing directory did not prove the new name durable. The bytes may
  /// already be installed; callers must treat durability as unproven rather
  /// than assuming either the old or new archive.
  case archiveDurabilityUnproven(String)
  /// The just-written file-backed archive could not be opened or streamed
  /// for the verification pass composition requires before installation.
  case archiveUnreadable(String)
}

/// A boot-set archive and the verification established before it was emitted.
public struct BootSetComposition: Equatable, Sendable {
  public var archive: [UInt8]
  public var verification: BootSetVerification

  public init(archive: [UInt8], verification: BootSetVerification) {
    self.archive = archive
    self.verification = verification
  }
}

private func requireSigned(
  _ image: ImageVerification, member: String
) throws(BootSetCompositionRejection) {
  if !image.signed { throw .unsignedImage(member) }
}

/// Enforce the production signature requirement over an already verified
/// boot set. The in-memory and file-backed composition forms share exactly
/// this proof so neither boundary admits an unsigned production member the
/// other refuses.
public func requireBootSetCompositionSignatures(
  _ verification: BootSetVerification, driverNames: [String]
) throws(BootSetCompositionRejection) {
  try requireSigned(verification.kernel, member: "kernel")
  try requireSigned(verification.initProcess, member: "tessera.init")
  try requireSigned(verification.deviceKitManager, member: "devicekit.manager")
  try requireSigned(verification.libTessera, member: "LibTessera")
  for (driver, name) in zip(verification.drivers, driverNames) {
    try requireSigned(driver, member: name)
  }
}

/// Pack and prove one complete boot set.
///
/// `driverNames` is the installation policy in load order. The archive bytes
/// are independent of the order of `members` because the TIRA producer sorts
/// paths bytewise. With `requiringSignatures` true, composition is the
/// production artifact boundary: unsigned bring-up images are structurally
/// valid but are refused before an archive is returned. Pass false only for
/// an explicitly unsigned bring-up composition.
public func composeBootSetArtifact(
  _ members: [BootSetMember], architecture: KernelImageArchitecture, driverNames: [String],
  requiringSignatures: Bool = true
) throws(BootSetCompositionRejection) -> BootSetComposition {
  let archive: [UInt8]
  do {
    archive = try packCompleteBootSetArchive(members, driverNames: driverNames)
  } catch let error {
    throw .archive(error)
  }

  let verification: BootSetVerification
  do {
    verification = try verifyBootSetArtifact(
      archive, architecture: architecture, driverNames: driverNames)
  } catch let rejection {
    throw .verification(rejection)
  }

  if requiringSignatures {
    try requireBootSetCompositionSignatures(verification, driverNames: driverNames)
  }

  return BootSetComposition(archive: archive, verification: verification)
}
