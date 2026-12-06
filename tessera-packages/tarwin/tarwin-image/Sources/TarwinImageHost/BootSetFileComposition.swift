import Foundation
import TarbootSet
import TarwinImage
import TarwinImageLink

// File-backed composition of one complete TIRA boot-set artifact (Tarwin
// §6.3): the streaming counterpart of TarwinImageLink's in-memory
// composeBootSetArtifact. Member payloads pass through bounded chunks rather
// than one archive-sized resident copy, so a production boot set's size is
// not the composing machine's memory requirement. The proof order is the
// in-memory form's own: the archive is packed into a temporary file beside
// its destination, the exact inventory and native-image verification of
// ImageVerification.swift runs over the written bytes before installation,
// the production signature requirement is the shared
// requireBootSetCompositionSignatures proof, and only then does the archive
// replace its destination atomically. A refused composition removes the
// temporary file and never leaves a partial or unverified artifact at the
// destination.

/// Pack member files into one boot-set archive at `destination`, streaming
/// every payload through bounded memory, and install it only after the same
/// inventory, native-image role and production signature proofs the
/// in-memory composition requires.
///
/// The produced bytes are the canonical archive `packCompleteBootSetArchive`
/// returns for equal contents, so the artifact is byte-identical to the
/// in-memory composition of the same members. `driverNames` is the
/// installation policy in load order. With `requiringSignatures` true the
/// composition is the production artifact boundary; pass false only for an
/// explicitly unsigned bring-up composition. The archive's detached TSG1
/// signature, chain enrollment and signer policy remain separate
/// release-policy steps.
@discardableResult
public func composeBootSetArtifactFiles(
  _ members: [BootSetFileMember], architecture: KernelImageArchitecture,
  driverNames: [String], requiringSignatures: Bool = true, to destination: String
) throws(BootSetCompositionRejection) -> BootSetVerification {
  let temporary = destination + ".compose." + UUID().uuidString
  var installed = false
  defer {
    if !installed { try? FileManager.default.removeItem(atPath: temporary) }
  }

  do {
    try packCompleteBootSetArchiveFiles(members, driverNames: driverNames, to: temporary)
  } catch let error {
    switch error {
    case .archive(let archiveError):
      throw .archive(archiveError)
    case .unreadableMember(let file, let archivePath):
      throw .memberUnreadable(file: file, archivePath: archivePath)
    case .unwritableArchive:
      throw .archiveUnwritable(destination)
    case .undurableArchive:
      throw .archiveDurabilityUnproven(destination)
    }
  }

  guard let source = ArchiveFileByteSource.open(temporary), source.byteCount() != 0 else {
    throw .archiveUnreadable(destination)
  }
  let verification: BootSetVerification
  do {
    verification = try verifyBootSetArtifact(
      source, architecture: architecture, driverNames: driverNames)
  } catch let rejection {
    throw .verification(rejection)
  }
  guard !source.failed else { throw .archiveUnreadable(destination) }

  if requiringSignatures {
    try requireBootSetCompositionSignatures(verification, driverNames: driverNames)
  }

  let manager = FileManager.default
  let temporaryURL = URL(fileURLWithPath: temporary)
  let destinationURL = URL(fileURLWithPath: destination)
  do {
    if manager.fileExists(atPath: destination) {
      _ = try manager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
    } else {
      try manager.moveItem(at: temporaryURL, to: destinationURL)
    }
  } catch {
    throw .archiveUnwritable(destination)
  }
  installed = true
  return verification
}
