import Foundation
import Tarboot
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority

// Train validation evidence (TVV): the small canonical artifact release CI
// can retain after an offline packaging gate succeeds. The artifact answers a
// different question from the release inventories. TRL1 and TRB1 bind release
// bytes; TVV binds those bytes to the exact installation policy and semantic
// report under which a validator accepted them. It is evidence for audit and
// reproduction, never a substitute for validation: `evidencecheck` validates
// the named artifact again under the same policy and requires bit-for-bit
// equality with the retained record.
//
// The record is deliberately small and fixed-width. Policy objects themselves
// can be large or deployment-sensitive, so the record carries their counts,
// the effective revocation byte count and one digest of a canonical framing
// of the exact ordered root certificates, trust class, revocation members,
// boot-driver archive paths,
// validation instant and security floor. It likewise carries one digest of a
// canonical encoding of the complete validation report, including the signed
// train window, delta-base population, recovery boot-set facts and inventory
// facts where the operation has them. The train, kernel architecture, basic
// versions, subject size and subject digest remain directly inspectable.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 56 56 31` ("TVV1", the stable record-family spelling), `u32` format version |
// | 8 | `u64` operation |
// | 16 | `u8` train year, month, week; kernel architecture + 1; trust class; 3 zero bytes |
// | 24 | `u64` train security version |
// | 32 | `i64` certificate-validation instant as its little-endian bit pattern |
// | 40 | `u64` installation security floor |
// | 48 | `u64` trusted-root count |
// | 56 | `u64` boot-driver count |
// | 64 | `u64` effective revocation-member bytes |
// | 72 | `u64` validation-subject bytes |
// | 80 | target system root |
// | 112 | train kernel digest |
// | 144 | whole-subject SHA-256 |
// | 176 | canonical validation-report digest |
// | 208 | canonical installation-policy digest |
// | 240 | eight zero bytes in format version 1 |
// | 248 | SHA-256 of every preceding byte in format version 1 |
//
// In format version 2 offsets 240 and 248 carry the train-population count
// and digest and the trailer moves to offset 280. Format version 3 uses those
// offsets as the operation's exact-object binding: the train-population count
// and digest for catalog-population operations, or the consumed TPK1 package's
// byte count and whole-object digest for single-train operations that validate
// a package or one of its derivatives (`trainPublication`, which has no package
// input, leaves both zero). Version 3 adds the canonical exact
// train-publication lineage digest at offset 280 and the exact recovery
// boot-set object lineage digest at offset 312 (zero when the operation does
// not authenticate a recovery pair), and carries its trailing SHA-256 over
// bytes 0..<344 at offset 344.
//
// Operations are 1 train package validation, 2 complete release-layout
// validation, 3 macOS ZIP64 transport validation, 4 macOS UDIF transport
// validation, 5 release-bundle validation, 6 bootable recovery volume-image
// validation, 7 physical recovery disk-image validation, 8 exact local
// mirror-layout validation, 9 carried recovery-media validation, 10 bootable
// recovery-media validation, 11 complete mirror-release validation, 12 served
// mirror object-payload validation, 13 served mirror discovery validation,
// 14 complete served mirror-site validation, 15 served mirror package-fetch
// validation, 16 catalog-selected served mirror package-fetch validation and
// 17 exact publication-tree validation before packing.
// For
// single artifacts the subject is the artifact's whole byte object. For
// directory layouts the subject is the canonical inventory object whose
// digests bind the tree: TRL1 for a release layout and TRB1 for a release
// bundle. A mirror object payload has no inventory object, so its subject is
// the canonical extracted-tree transcript whose digest extraction established
// while writing and validation carried across exact byte comparison; its byte
// count is the aggregate compared object bytes. A complete mirror release tree
// likewise uses its canonical root-relative path/size/file-digest transcript,
// with its byte count covering every catalog, metadata and publication-object
// byte. Exact publication validation uses a canonical path/size/object-digest
// transcript of every publication object, with its byte count covering those
// objects. A tree can therefore be audited without a second large-object pass,
// while validation itself still performs the complete byte and authentication
// checks before evidence is made.
//
// Format version 1 is the 280-byte record above and attests one train under
// one effective revocation member. A complete mirror release may authenticate
// several train versions or architectures, each with its own effective empty
// revocation member when none is supplied. Legacy complete mirror-release and
// served mirror-site evidence used format version 2,
// a 312-byte record whose fields through offset 208 describe the first train
// in the canonical catalog order and whose shared-policy fields are augmented
// as follows: `revocationBytes` is the aggregate byte count of every train's
// effective revocation member; offset 240 carries the `u64` train-population
// count; offset 248 carries the canonical train-population digest; and offset
// 280 carries the format-version-2 trailing SHA-256 over every preceding byte.
// The policy digest of a version-2 record frames the shared trust inputs and
// boot drivers plus every train's effective revocation member in the same
// canonical population order, so a multi-train mirror cannot hide a different
// anti-rollback policy behind the first train's fields.
//
// Format version 3 is the 376-byte lineage-bound record new validation emits.
// Its publication digest covers the complete authenticated train report,
// including signed train-window and delta-base facts plus the exact object
// tree evidence validation established. Package-consuming operations also
// carry the exact TPK1 container's size and whole-object digest, closing the
// canonical format-version-1/format-version-2 container substitution left by
// equality of extracted publication bytes. Operations that authenticate a
// recovery pair also carry a digest covering the boot-set facts and the exact
// archive/signature bytes supplied to that authentication. These fields close
// the substitution gap left by semantic equality: an exact operation
// population cannot mix artifacts that merely describe the same train version
// while coming from different package containers, publication object trees or
// recovery bytes. Versions 1 and 2 remain decodable so retained historical
// evidence can be reproduced byte-for-byte by `evidencecheck` after
// revalidation.

/// The offline packaging validation operation a TVV evidence record attests.
public enum TrainValidationEvidenceOperation: UInt64, Equatable, Sendable {
  case trainPackage = 1
  case releaseLayout = 2
  case macOSArchive = 3
  case macOSDiskImage = 4
  case releaseBundle = 5
  case recoveryVolumeImage = 6
  case recoveryDiskImage = 7
  case mirrorLayout = 8
  case carriedRecoveryMedia = 9
  case bootableRecoveryMedia = 10
  case mirrorRelease = 11
  case servedMirrorPayload = 12
  case servedMirrorDiscovery = 13
  case servedMirrorSite = 14
  /// Validation that a retained TPK1 archive is exactly the canonical archive
  /// a served mirror currently reconstructs under installation trust.
  case servedMirrorFetch = 15
  /// Validation that catalog-driven selection and installation-trust
  /// reconstruction resolve a retained TPK1 archive to the same canonical
  /// package. The outcome binds the complete catalog/metadata selection proof
  /// as well as the object transfer proof of operation 15.
  case servedMirrorSelectedFetch = 16
  /// Validation of the exact publication directory before it is packed. Its
  /// subject is the canonical path/size/object-digest transcript established
  /// during validation rather than a reopened mutable tree.
  case trainPublication = 17
}

/// The fixed canonical size of a format-version-1 validation evidence record.
public let trainValidationEvidenceBytes = 280
/// The fixed canonical size of a format-version-2 validation evidence record.
/// Version 2 exists for operations whose subject authenticates a population of
/// trains rather than one train.
public let trainValidationEvidenceV2Bytes = 312
/// The fixed canonical size of a format-version-3 validation evidence record.
/// Version 3 carries the exact train-publication and recovery-object lineage
/// bindings an exact evidence-population gate compares across operations.
public let trainValidationEvidenceV3Bytes = 376
public let trainValidationEvidenceFormatVersion: UInt64 = 1
public let trainValidationEvidenceFormatVersion2: UInt64 = 2
public let trainValidationEvidenceFormatVersion3: UInt64 = 3
public let trainValidationEvidenceObjectName = "validation.tvv"

/// The train population binding carried by format-version-2 and
/// format-version-3 evidence records whose operation authenticates a catalog
/// population. The digest frames every release prefix and authenticated train identity in
/// canonical catalog order; the direct train fields of the record remain the
/// first entry of that population rather than a substitute for it.
public struct TrainValidationTrainPopulation: Equatable, Sendable {
  public var count: UInt64
  public var digest: Digest256

  public init(count: UInt64, digest: Digest256) {
    self.count = count
    self.digest = digest
  }
}

/// The first way validation-evidence emission or checking fails its contract.
public enum TrainValidationEvidenceError: Error, Equatable, CustomStringConvertible {
  case malformedEvidence(String)
  case evidenceDigestMismatch
  case evidenceMismatch(String)
  case unsupportedReport(String)
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)

  public var description: String {
    switch self {
    case .malformedEvidence(let detail): return "malformed train validation evidence: \(detail)"
    case .evidenceDigestMismatch: return "train validation evidence digest mismatch"
    case .evidenceMismatch(let detail): return "validation evidence does not reproduce: \(detail)"
    case .unsupportedReport(let detail): return "validation report cannot become evidence: \(detail)"
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "validation evidence output exists: \(path)"
    }
  }
}

/// The object binding a validation evidence record carries. For a tree this
/// is the canonical inventory object or exact tree transcript digest; `bytes`
/// is the corresponding inventory-object or validated regular-file byte count.
public struct TrainValidationSubjectEvidence: Equatable, Sendable {
  public var bytes: UInt64
  public var digest: Digest256

  public init(bytes: UInt64, digest: Digest256) {
    self.bytes = bytes
    self.digest = digest
  }
}

/// What one successful offline packaging validation established, bound to
/// the exact installation policy and subject evidence it used.
public struct TrainValidationEvidence: Equatable {
  public var operation: TrainValidationEvidenceOperation
  public var train: TarwinTrainVersion
  public var kernelArchitecture: KernelImageArchitecture
  public var trust: InstallationTrust
  public var securityVersion: UInt64
  public var now: Int64
  public var securityFloor: UInt64
  public var trustedRootCount: UInt64
  public var bootDriverCount: UInt64
  public var revocationBytes: UInt64
  public var systemRoot: Digest256
  public var kernelDigest: Digest256
  public var subject: TrainValidationSubjectEvidence
  public var outcomeDigest: Digest256
  public var policyDigest: Digest256
  /// Canonical digest of the complete authenticated train publication,
  /// including the exact object-tree evidence validation established. Format
  /// version 3 requires it; legacy versions 1 and 2 predate the binding.
  public var trainPublicationLineageDigest: Digest256?
  /// Canonical digest of the exact recovery boot-set archive/signature pair
  /// for operations that authenticate one, nil for train-only operations.
  public var recoveryBootSetLineageDigest: Digest256?
  /// Whole-object evidence of the exact TPK1 container a single-train
  /// package-consuming operation validated. Direct publication validation has
  /// no package input and catalog-population operations use their population
  /// extension instead, so both leave this nil.
  public var trainPackageObject: TrainValidationSubjectEvidence?
  /// Population binding present in format-version-2 records and in the
  /// population operations of format version 3. It is nil in a
  /// format-version-1 single-train record and non-nil for complete mirror
  /// release or served mirror-site evidence.
  public var trainPopulation: TrainValidationTrainPopulation?

  public init(
    operation: TrainValidationEvidenceOperation, train: TarwinTrainVersion,
    kernelArchitecture: KernelImageArchitecture, trust: InstallationTrust,
    securityVersion: UInt64, now: Int64, securityFloor: UInt64,
    trustedRootCount: UInt64, bootDriverCount: UInt64, revocationBytes: UInt64,
    systemRoot: Digest256, kernelDigest: Digest256,
    subject: TrainValidationSubjectEvidence, outcomeDigest: Digest256,
    policyDigest: Digest256,
    trainPopulation: TrainValidationTrainPopulation? = nil,
    trainPublicationLineageDigest: Digest256? = nil,
    recoveryBootSetLineageDigest: Digest256? = nil,
    trainPackageObject: TrainValidationSubjectEvidence? = nil
  ) {
    self.operation = operation
    self.train = train
    self.kernelArchitecture = kernelArchitecture
    self.trust = trust
    self.securityVersion = securityVersion
    self.now = now
    self.securityFloor = securityFloor
    self.trustedRootCount = trustedRootCount
    self.bootDriverCount = bootDriverCount
    self.revocationBytes = revocationBytes
    self.systemRoot = systemRoot
    self.kernelDigest = kernelDigest
    self.subject = subject
    self.outcomeDigest = outcomeDigest
    self.policyDigest = policyDigest
    self.trainPopulation = trainPopulation
    self.trainPublicationLineageDigest = trainPublicationLineageDigest
    self.recoveryBootSetLineageDigest = recoveryBootSetLineageDigest
    self.trainPackageObject = trainPackageObject
  }
}

private func evidenceWriteWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}

private func evidenceReadWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func evidenceCopyDigest(_ digest: Digest256, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<32 { bytes[offset + index] = digest.byte(index) }
}

private func evidenceSHA256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func evidenceArchitectureByte(_ architecture: KernelImageArchitecture) -> UInt8 {
  switch architecture {
  case .aarch64: return 1
  case .x64: return 2
  case .rv64: return 3
  }
}

private func evidenceArchitecture(_ byte: UInt8) -> KernelImageArchitecture? {
  switch byte {
  case 1: return .aarch64
  case 2: return .x64
  case 3: return .rv64
  default: return nil
  }
}

private func evidenceTrustByte(_ trust: InstallationTrust) -> UInt8 {
  switch trust {
  case .certified: return 1
  case .standard: return 2
  }
}

private func evidenceTrust(_ byte: UInt8) -> InstallationTrust? {
  switch byte {
  case 1: return .certified
  case 2: return .standard
  default: return nil
  }
}

private func evidenceSignerByte(_ signer: BootSignerClass) -> UInt8 {
  switch signer {
  case .tesseraRelease: return 1
  case .device: return 2
  case .developer: return 3
  case .userPlatform: return 4
  }
}

private func evidenceUpdateWord(_ hash: inout SHA256, _ value: UInt64, bytes count: Int = 8) {
  var frame = [UInt8](repeating: 0, count: count)
  for index in 0..<count { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  frame.withUnsafeBytes { hash.update($0) }
}

private func evidenceUpdateBytes(_ hash: inout SHA256, _ bytes: [UInt8]) {
  bytes.withUnsafeBytes { hash.update($0) }
}

/// Digest the exact ordered installation policy in a canonical framed form.
/// Root order, duplicate roots, revocation bytes and driver order are all
/// significant because the authority consumes them in that order or as the
/// exact enrollment set supplied by the caller.
private func validationPolicyDigest(
  options: TrainPublicationValidationOptions, train: TarwinTrainVersion
) throws -> (digest: Digest256, revocationBytes: UInt64) {
  var hash = SHA256()
  evidenceUpdateWord(&hash, UInt64(evidenceTrustByte(options.trust)), bytes: 1)
  evidenceUpdateWord(&hash, UInt64(bitPattern: options.now))
  evidenceUpdateWord(&hash, options.securityFloor)
  evidenceUpdateWord(&hash, UInt64(options.trustedRoots.count))
  for root in options.trustedRoots {
    evidenceUpdateWord(&hash, UInt64(evidenceSignerByte(root.signerClass)), bytes: 1)
    evidenceUpdateWord(&hash, UInt64(root.der.count))
    evidenceUpdateBytes(&hash, root.der)
  }
  let revocations = options.revocations ?? emptyRevocations(train: train)
  evidenceUpdateWord(&hash, UInt64(revocations.count))
  evidenceUpdateBytes(&hash, revocations)
  evidenceUpdateWord(&hash, UInt64(options.bootDrivers.count))
  for driver in options.bootDrivers {
    let bytes = Array(driver.utf8)
    evidenceUpdateWord(&hash, UInt64(bytes.count))
    evidenceUpdateBytes(&hash, bytes)
  }
  return (hash.finish(), UInt64(revocations.count))
}

private struct EvidenceOutcomeWriter {
  private(set) var bytes: [UInt8] = []

  mutating func byte(_ value: UInt8) { bytes.append(value) }

  mutating func word(_ value: UInt64, count: Int = 8) {
    for index in 0..<count { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8))) }
  }

  mutating func digest(_ value: Digest256) {
    for index in 0..<32 { bytes.append(value.byte(index)) }
  }

  mutating func train(_ value: TarwinTrainVersion) {
    byte(value.year)
    byte(value.month)
    byte(value.week)
  }

  mutating func architecture(_ value: KernelImageArchitecture) {
    byte(evidenceArchitectureByte(value))
  }

  mutating func text(_ value: String) {
    let encoded = Array(value.utf8)
    word(UInt64(encoded.count))
    bytes.append(contentsOf: encoded)
  }

  mutating func catalogEntry(_ entry: TrainReleaseCatalogEntry) {
    text(entry.releasePrefix)
    train(entry.train)
    architecture(entry.kernelArchitecture)
    word(entry.securityVersion)
    digest(entry.systemRoot)
    digest(entry.packageDigest)
    word(entry.packageBytes)
    word(entry.metadataBytes)
    digest(entry.metadataDigest)
  }

  mutating func publication(_ report: TrainPublicationReport) throws {
    guard let architecture = report.kernelArchitecture else {
      throw TrainValidationEvidenceError.unsupportedReport("train kernel architecture is absent")
    }
    train(report.train)
    self.architecture(architecture)
    digest(report.systemRoot)
    digest(report.kernelDigest)
    word(report.securityVersion)
    word(report.wholeImageBytes)
    byte(report.kernelChanged ? 1 : 0)
    byte(report.firmwareChanged ? 1 : 0)
    byte(report.tarbootChanged ? 1 : 0)
    word(UInt64(report.trainWindow.count), count: 1)
    for index in 0..<report.trainWindow.count { train(report.trainWindow[index]) }
    word(UInt64(report.deltaBases.count))
    for base in report.deltaBases { digest(base) }
  }

  mutating func recovery(_ report: RecoveryBootSetReport) throws {
    guard let architecture = report.kernelArchitecture else {
      throw TrainValidationEvidenceError.unsupportedReport("recovery kernel architecture is absent")
    }
    word(report.securityVersion)
    digest(report.systemRoot)
    digest(report.kernelDigest)
    word(report.kernelOptions)
    byte(report.debugImage ? 1 : 0)
    self.architecture(architecture)
  }

  mutating func releaseLayout(_ report: TrainReleaseLayoutReport) throws {
    try publication(report.train)
    try recovery(report.bootSet)
    let inventory = encodeTrainReleaseInventory(report.inventory)
    word(UInt64(inventory.count))
    bytes.append(contentsOf: inventory)
  }

  mutating func releaseBundle(_ report: TrainReleaseBundleReport) throws {
    try releaseLayout(report.release)
    word(report.archiveBytes)
    word(report.diskImageBytes)
    let inventory = encodeTrainReleaseBundleInventory(report.inventory)
    word(UInt64(inventory.count))
    bytes.append(contentsOf: inventory)
  }

  mutating func bootableMedia(_ report: BootableRecoveryMediaReport) throws {
    try publication(report.train)
    try recovery(report.bootSet)
  }

  mutating func mirrorLayout(_ report: TrainMirrorLayoutReport) throws {
    try publication(report.train)
    word(UInt64(report.objects))
    word(report.bytes)
    digest(report.treeDigest)
  }

  mutating func mirrorRelease(_ report: TrainMirrorReleaseReport) throws {
    let catalog = encodeTrainReleaseCatalog(report.catalog)
    word(UInt64(catalog.count))
    bytes.append(contentsOf: catalog)
    word(UInt64(report.trains.count))
    for train in report.trains { try publication(train) }
    word(UInt64(report.publicationObjects))
    word(report.publicationBytes)
    word(report.metadataBytes)
    word(report.catalogBytes)
    word(report.treeBytes)
    digest(report.treeDigest)
  }

  mutating func servedMirrorPayload(_ report: TrainMirrorReport) throws {
    try publication(report.train)
    word(UInt64(report.objects))
    word(report.bytes)
    digest(report.treeDigest)
  }

  mutating func servedMirrorDiscovery(_ report: TrainMirrorDiscoveryReport) throws {
    try publication(report.train)
    let encodedMetadata = encodeTrainReleaseMetadata(report.metadata)
    word(UInt64(encodedMetadata.count))
    bytes.append(contentsOf: encodedMetadata)
    catalogEntry(report.catalogEntry)
    word(UInt64(report.catalogEntries))
    word(report.metadataBytes)
    word(report.catalogBytes)
    digest(report.documentDigest)
  }

  mutating func servedMirrorFetch(_ report: TrainMirrorFetchReport) throws {
    try publication(report.train)
    let encodedMetadata = encodeTrainReleaseMetadata(report.metadata)
    word(UInt64(encodedMetadata.count))
    bytes.append(contentsOf: encodedMetadata)
    word(UInt64(report.objects))
    word(report.bytes)
    word(report.packageBytes)
    digest(report.packageDigest)
    word(report.formatVersion)
  }

  mutating func mirrorSelection(_ report: TrainMirrorSelectionReport) {
    word(UInt64(report.catalogEntries))
    word(report.catalogBytes)
    catalogEntry(report.entry)
    let encodedMetadata = encodeTrainReleaseMetadata(report.metadata)
    word(UInt64(encodedMetadata.count))
    bytes.append(contentsOf: encodedMetadata)
    word(report.metadataBytes)
  }

  mutating func servedMirrorSelectedFetch(_ report: TrainMirrorSelectedFetchReport) throws {
    mirrorSelection(report.selection)
    try servedMirrorFetch(report.package)
  }

  mutating func servedMirrorSite(_ report: TrainMirrorSiteReport) throws {
    let catalog = encodeTrainReleaseCatalog(report.catalog)
    word(UInt64(catalog.count))
    bytes.append(contentsOf: catalog)
    word(UInt64(report.trains.count))
    for train in report.trains { try publication(train) }
    word(UInt64(report.releases.count))
    for release in report.releases {
      text(release.releasePrefix)
      let metadata = encodeTrainReleaseMetadata(release.metadata)
      word(UInt64(metadata.count))
      bytes.append(contentsOf: metadata)
      word(UInt64(release.objects))
      word(release.bytes)
      digest(release.treeDigest)
    }
    word(UInt64(report.catalogEntries))
    word(report.catalogBytes)
    word(report.metadataBytes)
    word(UInt64(report.objects))
    word(report.objectBytes)
    word(report.treeBytes)
    digest(report.treeDigest)
  }

  mutating func carriedRecoveryMedia(_ report: TrainRecoveryMediaValidationReport) throws {
    try publication(report.train)
    word(report.mediaBytes)
    digest(report.mediaDigest)
  }

  mutating func bootableRecoveryMediaArtifact(
    _ report: BootableRecoveryMediaValidationReport
  ) throws {
    try bootableMedia(report.media)
    word(report.mediaBytes)
    digest(report.mediaDigest)
  }
}

/// Digest a catalog-ordered train population. Entries include the release
/// prefix because mirror operations validate that exact document namespace,
/// not merely an unordered set of train facts.
private func catalogTrainPopulation(
  catalog: TrainReleaseCatalog, trains: [TrainPublicationReport], inconsistency: String
) throws -> TrainValidationTrainPopulation {
  guard !trains.isEmpty, trains.count <= trainReleaseCatalogMaximumEntries,
    trains.count == catalog.entries.count
  else { throw TrainValidationEvidenceError.unsupportedReport(inconsistency) }
  var writer = EvidenceOutcomeWriter()
  writer.word(UInt64(trains.count))
  for (entry, train) in zip(catalog.entries, trains) {
    guard let architecture = train.kernelArchitecture else {
      throw TrainValidationEvidenceError.unsupportedReport("train kernel architecture is absent")
    }
    guard entry.train == train.train, entry.kernelArchitecture == architecture,
      entry.systemRoot == train.systemRoot, entry.securityVersion == train.securityVersion
    else { throw TrainValidationEvidenceError.unsupportedReport(inconsistency) }
    let prefix = Array(entry.releasePrefix.utf8)
    writer.word(UInt64(prefix.count))
    for byte in prefix { writer.byte(byte) }
    writer.train(train.train)
    writer.architecture(architecture)
    writer.word(train.securityVersion)
    writer.digest(train.systemRoot)
    writer.digest(train.kernelDigest)
  }
  return TrainValidationTrainPopulation(
    count: UInt64(trains.count), digest: evidenceSHA256(writer.bytes))
}

/// Digest the train population a complete mirror release validated.
private func mirrorReleaseTrainPopulation(
  report: TrainMirrorReleaseReport
) throws -> TrainValidationTrainPopulation {
  try catalogTrainPopulation(
    catalog: report.catalog, trains: report.trains,
    inconsistency: "mirror release train population is inconsistent")
}

/// Digest the train population a complete served mirror site validated.
private func mirrorSiteTrainPopulation(
  report: TrainMirrorSiteReport
) throws -> TrainValidationTrainPopulation {
  guard report.catalogEntries == report.catalog.entries.count,
    report.releases.count == report.catalog.entries.count
  else {
    throw TrainValidationEvidenceError.unsupportedReport("mirror site train population is inconsistent")
  }
  return try catalogTrainPopulation(
    catalog: report.catalog, trains: report.trains,
    inconsistency: "mirror site train population is inconsistent")
}

/// Digest the installation policy of a multi-train validation. Shared roots,
/// trust class, instant, floor and boot drivers are framed once; every train's
/// effective revocation member is then framed in canonical population order.
/// This differs deliberately from the single-train digest because an omitted
/// revocation member expands to a train-specific empty member for each train.
private func validationPolicyDigest(
  options: TrainPublicationValidationOptions, trains: [TrainPublicationReport],
  revocationOverrides: [[UInt8]?]? = nil
) throws -> (digest: Digest256, revocationBytes: UInt64) {
  var hash = SHA256()
  evidenceUpdateWord(&hash, UInt64(evidenceTrustByte(options.trust)), bytes: 1)
  evidenceUpdateWord(&hash, UInt64(bitPattern: options.now))
  evidenceUpdateWord(&hash, options.securityFloor)
  evidenceUpdateWord(&hash, UInt64(options.trustedRoots.count))
  for root in options.trustedRoots {
    evidenceUpdateWord(&hash, UInt64(evidenceSignerByte(root.signerClass)), bytes: 1)
    evidenceUpdateWord(&hash, UInt64(root.der.count))
    evidenceUpdateBytes(&hash, root.der)
  }
  evidenceUpdateWord(&hash, UInt64(options.bootDrivers.count))
  for driver in options.bootDrivers {
    let bytes = Array(driver.utf8)
    evidenceUpdateWord(&hash, UInt64(bytes.count))
    evidenceUpdateBytes(&hash, bytes)
  }
  if let revocationOverrides, revocationOverrides.count != trains.count {
    throw TrainValidationEvidenceError.unsupportedReport("revocation population is inconsistent")
  }
  evidenceUpdateWord(&hash, UInt64(trains.count))
  var revocationBytes: UInt64 = 0
  for (index, train) in trains.enumerated() {
    var revocations = options.revocations ?? emptyRevocations(train: train.train)
    if let override = revocationOverrides?[index], let bytes = override { revocations = bytes }
    evidenceUpdateWord(&hash, UInt64(train.train.year), bytes: 1)
    evidenceUpdateWord(&hash, UInt64(train.train.month), bytes: 1)
    evidenceUpdateWord(&hash, UInt64(train.train.week), bytes: 1)
    evidenceUpdateWord(&hash, UInt64(revocations.count))
    evidenceUpdateBytes(&hash, revocations)
    let (total, overflow) = revocationBytes.addingReportingOverflow(UInt64(revocations.count))
    guard !overflow else {
      throw TrainValidationEvidenceError.unsupportedReport("revocation population byte count overflows")
    }
    revocationBytes = total
  }
  return (hash.finish(), revocationBytes)
}

/// Resolve release-prefix keyed TRV1 members into the catalog population
/// order whose trains and reports evidence binds. Unknown keys are rejected
/// rather than silently omitted, because they are almost always an operator's
/// mismatch between validation inputs and the catalog namespace.
private func mirrorPopulationRevocationOverrides(
  catalog: TrainReleaseCatalog, sourceRevocations: [String: [UInt8]]
) throws -> [[UInt8]?] {
  for prefix in sourceRevocations.keys.sorted()
  where !catalog.entries.contains(where: { $0.releasePrefix == prefix }) {
    throw TrainValidationEvidenceError.unsupportedReport("revocation source prefix is absent")
  }
  return catalog.entries.map { sourceRevocations[$0.releasePrefix] }
}

private func mirrorReleaseOutcomeDigest(
  report: TrainMirrorReleaseReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.mirrorRelease.rawValue)
  try writer.mirrorRelease(report)
  return evidenceSHA256(writer.bytes)
}

private func servedMirrorPayloadOutcomeDigest(
  report: TrainMirrorReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.servedMirrorPayload.rawValue)
  try writer.servedMirrorPayload(report)
  return evidenceSHA256(writer.bytes)
}

private func servedMirrorDiscoveryOutcomeDigest(
  report: TrainMirrorDiscoveryReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.servedMirrorDiscovery.rawValue)
  try writer.servedMirrorDiscovery(report)
  return evidenceSHA256(writer.bytes)
}

private func servedMirrorFetchOutcomeDigest(
  report: TrainMirrorFetchReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.servedMirrorFetch.rawValue)
  try writer.servedMirrorFetch(report)
  return evidenceSHA256(writer.bytes)
}

private func servedMirrorSelectedFetchOutcomeDigest(
  report: TrainMirrorSelectedFetchReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.servedMirrorSelectedFetch.rawValue)
  try writer.servedMirrorSelectedFetch(report)
  return evidenceSHA256(writer.bytes)
}

private func servedMirrorSiteOutcomeDigest(
  report: TrainMirrorSiteReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.servedMirrorSite.rawValue)
  try writer.servedMirrorSite(report)
  return evidenceSHA256(writer.bytes)
}

private func publicationOutcomeDigest(
  operation: TrainValidationEvidenceOperation, report: TrainPublicationReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(operation.rawValue)
  try writer.publication(report)
  return evidenceSHA256(writer.bytes)
}

private func layoutOutcomeDigest(
  operation: TrainValidationEvidenceOperation, report: TrainReleaseLayoutReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(operation.rawValue)
  try writer.releaseLayout(report)
  return evidenceSHA256(writer.bytes)
}

private func diskImageOutcomeDigest(
  report: MacOSReleaseDiskImageValidationReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.macOSDiskImage.rawValue)
  try writer.releaseLayout(report.release)
  writer.word(report.imageBytes)
  return evidenceSHA256(writer.bytes)
}

private func bundleOutcomeDigest(
  report: TrainReleaseBundleReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.releaseBundle.rawValue)
  try writer.releaseBundle(report)
  return evidenceSHA256(writer.bytes)
}

private func mirrorLayoutOutcomeDigest(
  report: TrainMirrorLayoutReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.mirrorLayout.rawValue)
  try writer.mirrorLayout(report)
  return evidenceSHA256(writer.bytes)
}

private func carriedMediaOutcomeDigest(
  report: TrainRecoveryMediaValidationReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.carriedRecoveryMedia.rawValue)
  try writer.carriedRecoveryMedia(report)
  return evidenceSHA256(writer.bytes)
}

private func bootableMediaArtifactOutcomeDigest(
  report: BootableRecoveryMediaValidationReport
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(TrainValidationEvidenceOperation.bootableRecoveryMedia.rawValue)
  try writer.bootableRecoveryMediaArtifact(report)
  return evidenceSHA256(writer.bytes)
}

private func recoveryImageOutcomeDigest(
  operation: TrainValidationEvidenceOperation, media: BootableRecoveryMediaReport,
  imageBytes: UInt64, imageDigest: Digest256
) throws -> Digest256 {
  var writer = EvidenceOutcomeWriter()
  writer.word(operation.rawValue)
  try writer.bootableMedia(media)
  writer.word(imageBytes)
  writer.digest(imageDigest)
  return evidenceSHA256(writer.bytes)
}

private func trainPublicationLineageDigest(
  _ report: TrainPublicationReport
) throws -> Digest256 {
  guard let tree = report.tree else {
    throw TrainValidationEvidenceError.unsupportedReport("publication tree evidence is absent")
  }
  var writer = EvidenceOutcomeWriter()
  try writer.publication(report)
  writer.word(tree.bytes)
  writer.digest(tree.digest)
  return evidenceSHA256(writer.bytes)
}

private func recoveryBootSetLineageDigest(
  _ report: RecoveryBootSetReport
) throws -> Digest256 {
  guard let object = report.object else {
    throw TrainValidationEvidenceError.unsupportedReport("recovery boot-set object evidence is absent")
  }
  var writer = EvidenceOutcomeWriter()
  try writer.recovery(report)
  writer.word(object.bytes)
  writer.digest(object.digest)
  return evidenceSHA256(writer.bytes)
}

/// Whether the operation's input boundary includes one exact TPK1 package
/// object. Direct publication validation has none, while catalog-population
/// operations bind their package population through the complete document
/// tree instead of this single-object extension.
func operationConsumesTrainPackageObject(
  _ operation: TrainValidationEvidenceOperation
) -> Bool {
  switch operation {
  case .trainPublication, .mirrorRelease, .servedMirrorSite:
    return false
  case .trainPackage, .releaseLayout, .macOSArchive, .macOSDiskImage, .releaseBundle,
    .recoveryVolumeImage, .recoveryDiskImage, .mirrorLayout, .carriedRecoveryMedia,
    .bootableRecoveryMedia, .servedMirrorPayload, .servedMirrorDiscovery,
    .servedMirrorFetch, .servedMirrorSelectedFetch:
    return true
  }
}

func operationAuthenticatesRecoveryBootSet(
  _ operation: TrainValidationEvidenceOperation
) -> Bool {
  switch operation {
  case .releaseLayout, .macOSArchive, .macOSDiskImage, .releaseBundle,
    .recoveryVolumeImage, .recoveryDiskImage, .bootableRecoveryMedia:
    return true
  case .trainPackage, .mirrorLayout, .carriedRecoveryMedia, .mirrorRelease,
    .servedMirrorPayload, .servedMirrorDiscovery, .servedMirrorSite, .servedMirrorFetch,
    .servedMirrorSelectedFetch, .trainPublication:
    return false
  }
}

/// Whether the operation's validation subject is itself the complete TPK1
/// object rather than a release inventory, media transcript or tree digest
/// derived from it. For those operations the directly inspectable subject
/// and the exact package-object extension are two spellings of one boundary;
/// allowing them to differ would let a manually joined report describe one
/// artifact while its audit subject named another.
private func operationSubjectIsTrainPackageObject(
  _ operation: TrainValidationEvidenceOperation
) -> Bool {
  switch operation {
  case .trainPackage, .servedMirrorFetch, .servedMirrorSelectedFetch:
    return true
  case .trainPublication, .releaseLayout, .macOSArchive, .macOSDiskImage,
    .releaseBundle, .recoveryVolumeImage, .recoveryDiskImage, .mirrorLayout,
    .carriedRecoveryMedia, .bootableRecoveryMedia, .mirrorRelease,
    .servedMirrorPayload, .servedMirrorDiscovery, .servedMirrorSite:
    return false
  }
}

private func makeEvidence(
  operation: TrainValidationEvidenceOperation, report: TrainPublicationReport,
  subject: TrainValidationSubjectEvidence, outcomeDigest: Digest256,
  options: TrainPublicationValidationOptions,
  recoveryBootSet: RecoveryBootSetReport? = nil,
  trainPackageObject: TrainValidationSubjectEvidence? = nil
) throws -> TrainValidationEvidence {
  guard let architecture = report.kernelArchitecture else {
    throw TrainValidationEvidenceError.unsupportedReport("train kernel architecture is absent")
  }
  if let trainPackageObject, let reportPackage = report.package, trainPackageObject != reportPackage {
    throw TrainValidationEvidenceError.unsupportedReport("train package object evidence is inconsistent")
  }
  let consumesPackage = operationConsumesTrainPackageObject(operation)
  let packageObject = consumesPackage ? (trainPackageObject ?? report.package) : nil
  if consumesPackage, packageObject == nil {
    throw TrainValidationEvidenceError.unsupportedReport("train package object evidence is absent")
  }
  if consumesPackage, let packageObject, (packageObject.bytes == 0 || packageObject.digest.isZero) {
    throw TrainValidationEvidenceError.unsupportedReport("train package object evidence is unestablished")
  }
  if operationSubjectIsTrainPackageObject(operation), packageObject != subject {
    throw TrainValidationEvidenceError.unsupportedReport("train package object evidence is not the validation subject")
  }
  let policy = try validationPolicyDigest(options: options, train: report.train)
  let publicationLineage = try trainPublicationLineageDigest(report)
  let recoveryLineage = try recoveryBootSet.map(recoveryBootSetLineageDigest)
  return TrainValidationEvidence(
    operation: operation, train: report.train, kernelArchitecture: architecture,
    trust: options.trust, securityVersion: report.securityVersion, now: options.now,
    securityFloor: options.securityFloor, trustedRootCount: UInt64(options.trustedRoots.count),
    bootDriverCount: UInt64(options.bootDrivers.count), revocationBytes: policy.revocationBytes,
    systemRoot: report.systemRoot, kernelDigest: report.kernelDigest, subject: subject,
    outcomeDigest: outcomeDigest, policyDigest: policy.digest,
    trainPublicationLineageDigest: publicationLineage, recoveryBootSetLineageDigest: recoveryLineage,
    trainPackageObject: packageObject)
}

private func fileSubjectEvidence(_ path: String) throws -> TrainValidationSubjectEvidence {
  guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
    throw TrainValidationEvidenceError.unreadable(path)
  }
  defer { try? handle.close() }
  var hash = SHA256()
  var total: UInt64 = 0
  while true {
    let chunk: Data
    do { chunk = try handle.read(upToCount: 1024 * 1024) ?? Data() }
    catch { throw TrainValidationEvidenceError.unreadable(path) }
    if chunk.isEmpty { break }
    total += UInt64(chunk.count)
    chunk.withUnsafeBytes { hash.update($0) }
  }
  return TrainValidationSubjectEvidence(bytes: total, digest: hash.finish())
}

/// Construct evidence for successful validation of an exact publication
/// directory before packing. The subject is the canonical object-tree binding
/// validation itself established: boot sets, signatures, manifests and image
/// digests are never reread from their mutable publication paths after the
/// semantic report succeeds. A report synthesized outside validation has no
/// such binding and is refused.
public func makeTrainPublicationValidationEvidence(
  report: TrainPublicationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  guard let tree = report.tree else {
    throw TrainValidationEvidenceError.unsupportedReport("publication tree evidence is absent")
  }
  return try makeEvidence(
    operation: .trainPublication, report: report,
    subject: TrainValidationSubjectEvidence(bytes: tree.bytes, digest: tree.digest),
    outcomeDigest: publicationOutcomeDigest(operation: .trainPublication, report: report),
    options: options)
}

/// Construct evidence for successful end-to-end TPK1 package validation from
/// the artifact binding validation itself verified. No mutable input path is
/// reopened: the subject is the package size and whole-object digest proved
/// by the archive pass whose extraction authenticated as `report.train`.
public func makeTrainPackageValidationEvidence(
  report: TrainPackageArtifactValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .trainPackage, report: report.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.packageBytes, digest: report.wholePackageDigest),
    outcomeDigest: publicationOutcomeDigest(operation: .trainPackage, report: report.train),
    options: options,
    trainPackageObject: TrainValidationSubjectEvidence(
      bytes: report.packageBytes, digest: report.wholePackageDigest))
}

/// Test seam and composition primitive for callers that have independently
/// established that `report` is the validation result for exactly `path`.
/// Production evidence uses the artifact report above so no mutable input is
/// reopened after validation.
func makeTrainPackageValidationEvidence(
  path: String, report: TrainPublicationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .trainPackage, report: report,
    subject: fileSubjectEvidence(path),
    outcomeDigest: publicationOutcomeDigest(operation: .trainPackage, report: report),
    options: options)
}

private func releaseLayoutSubject(
  _ report: TrainReleaseLayoutReport
) -> TrainValidationSubjectEvidence {
  let inventory = encodeTrainReleaseInventory(report.inventory)
  return TrainValidationSubjectEvidence(
    bytes: UInt64(inventory.count), digest: evidenceSHA256(inventory))
}

/// Construct evidence for successful complete release-layout validation.
/// The subject is the canonical TRL1 inventory whose object digests bind the
/// complete tree.
public func makeTrainReleaseLayoutValidationEvidence(
  report: TrainReleaseLayoutReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .releaseLayout, report: report.train,
    subject: releaseLayoutSubject(report),
    outcomeDigest: layoutOutcomeDigest(operation: .releaseLayout, report: report),
    options: options, recoveryBootSet: report.bootSet)
}

/// Construct evidence for successful canonical ZIP64 transport validation.
/// The subject is the artifact size and whole-object SHA-256 established by
/// validation's own structural and extraction pass, never a later reopen of
/// the mutable input path; the contained release layout is part of the
/// outcome digest.
public func makeMacOSArchiveValidationEvidence(
  report: MacOSReleaseArchiveValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .macOSArchive, report: report.release.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.archiveBytes, digest: report.archiveDigest),
    outcomeDigest: layoutOutcomeDigest(operation: .macOSArchive, report: report.release),
    options: options, recoveryBootSet: report.release.bootSet)
}

/// Construct evidence for successful canonical UDIF transport validation.
/// The subject is the artifact size and whole-object SHA-256 established by
/// validation's ordered media/XML/trailer pass; the report's image byte count
/// and contained layout are part of the outcome digest.
public func makeMacOSDiskImageValidationEvidence(
  report: MacOSReleaseDiskImageValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .macOSDiskImage, report: report.release.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.imageBytes, digest: report.imageDigest),
    outcomeDigest: diskImageOutcomeDigest(report: report),
    options: options, recoveryBootSet: report.release.bootSet)
}

private func releaseBundleSubject(
  _ report: TrainReleaseBundleReport
) -> TrainValidationSubjectEvidence {
  let inventory = encodeTrainReleaseBundleInventory(report.inventory)
  return TrainValidationSubjectEvidence(
    bytes: UInt64(inventory.count), digest: evidenceSHA256(inventory))
}

/// Construct evidence for successful release-bundle validation. The subject
/// is the canonical TRB1 family inventory whose object digests bind the
/// layout inventory and both macOS transports as one family.
public func makeTrainReleaseBundleValidationEvidence(
  report: TrainReleaseBundleReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .releaseBundle, report: report.release.train,
    subject: releaseBundleSubject(report),
    outcomeDigest: bundleOutcomeDigest(report: report),
    options: options, recoveryBootSet: report.release.bootSet)
}

/// Construct evidence for successful exact local mirror-layout validation.
/// The subject is the canonical object-tree transcript extraction hashed in
/// the same pass that wrote the authenticated publication; validation proved
/// the mirror namespace exact and every mirrored byte equal to that extraction,
/// so the digest binds the served upload tree rather than merely the package
/// container that carried it.
public func makeTrainMirrorLayoutValidationEvidence(
  report: TrainMirrorLayoutReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .mirrorLayout, report: report.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.bytes, digest: report.treeDigest),
    outcomeDigest: mirrorLayoutOutcomeDigest(report: report),
    options: options)
}

/// Construct evidence for successful complete mirror-release validation. The
/// subject is the canonical complete-tree transcript whose file entries bind
/// the catalog, every metadata object and every publication object validated
/// byte for byte. This is a format-version-3 population record because one
/// mirror tree can authenticate several train versions or architectures; its
/// direct train fields are the first canonical catalog entry, while the
/// population digest and multi-train policy digest bind every entry.
/// `sourceRevocations` is keyed by release prefix and supplies each
/// source-specific TRV1 member used by validation; a missing key falls back
/// to the operation-wide member or the train's empty member, exactly as the
/// validator did.
public func makeTrainMirrorReleaseValidationEvidence(
  report: TrainMirrorReleaseReport,
  options: TrainPublicationValidationOptions,
  sourceRevocations: [String: [UInt8]] = [:]
) throws -> TrainValidationEvidence {
  guard let primary = report.trains.first else {
    throw TrainValidationEvidenceError.unsupportedReport("mirror release train population is empty")
  }
  guard let architecture = primary.kernelArchitecture else {
    throw TrainValidationEvidenceError.unsupportedReport("train kernel architecture is absent")
  }
  let population = try mirrorReleaseTrainPopulation(report: report)
  let publicationLineage = try trainPublicationLineageDigest(primary)
  let policy = try validationPolicyDigest(
    options: options, trains: report.trains,
    revocationOverrides: try mirrorPopulationRevocationOverrides(
      catalog: report.catalog, sourceRevocations: sourceRevocations))
  return TrainValidationEvidence(
    operation: .mirrorRelease, train: primary.train, kernelArchitecture: architecture,
    trust: options.trust, securityVersion: primary.securityVersion, now: options.now,
    securityFloor: options.securityFloor, trustedRootCount: UInt64(options.trustedRoots.count),
    bootDriverCount: UInt64(options.bootDrivers.count), revocationBytes: policy.revocationBytes,
    systemRoot: primary.systemRoot, kernelDigest: primary.kernelDigest,
    subject: TrainValidationSubjectEvidence(
      bytes: report.treeBytes, digest: report.treeDigest),
    outcomeDigest: mirrorReleaseOutcomeDigest(report: report),
    policyDigest: policy.digest, trainPopulation: population,
    trainPublicationLineageDigest: publicationLineage)
}

/// Construct evidence for successful served mirror object-payload validation.
/// The subject is the same canonical extracted-tree transcript whose digest
/// extraction established while writing the authenticated publication. The
/// validator fetched every object through the device transport and compared
/// every served byte with that extraction, so the digest binds the exact
/// payload the mirror served without another large-object pass.
public func makeTrainMirrorValidationEvidence(
  report: TrainMirrorReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .servedMirrorPayload, report: report.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.bytes, digest: report.treeDigest),
    outcomeDigest: servedMirrorPayloadOutcomeDigest(report: report),
    options: options)
}

/// Construct evidence for successful served mirror discovery validation. The
/// subject is the canonical digest of the complete catalog/metadata document
/// pair the mirror served. Although installation trust remains inside the
/// signed train objects, this evidence binds the exact discovery boundary a
/// client would have used to select the train.
public func makeTrainMirrorDiscoveryValidationEvidence(
  report: TrainMirrorDiscoveryReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  let (subjectBytes, overflow) = report.metadataBytes.addingReportingOverflow(report.catalogBytes)
  guard !overflow else {
    throw TrainValidationEvidenceError.unsupportedReport("discovery document byte count overflows")
  }
  return try makeEvidence(
    operation: .servedMirrorDiscovery, report: report.train,
    subject: TrainValidationSubjectEvidence(
      bytes: subjectBytes, digest: report.documentDigest),
    outcomeDigest: servedMirrorDiscoveryOutcomeDigest(report: report),
    options: options)
}

/// Construct evidence for successful served mirror package-fetch validation.
/// The subject is the complete TPK1 byte object whose whole-object digest
/// (including the trailer) and size the exact local comparison proved; TRM1's
/// pre-trailer metadata identity remains bound inside the outcome rather than
/// being confused with the artifact object. The outcome
/// digest also binds the authenticated publication, canonical metadata,
/// transfer population and TPK1 format spelling, so evidence cannot be reused
/// for a different discoverable train even when its package digest collides
/// accidentally or is copied across records.
public func makeTrainMirrorFetchValidationEvidence(
  report: TrainMirrorFetchReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .servedMirrorFetch, report: report.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.packageBytes, digest: report.wholePackageDigest),
    outcomeDigest: servedMirrorFetchOutcomeDigest(report: report),
    options: options,
    trainPackageObject: TrainValidationSubjectEvidence(
      bytes: report.packageBytes, digest: report.wholePackageDigest))
}

/// Construct the historical single-train mirror-fetch evidence shape for
/// exact reproduction of retained TVV records predating format version 3.
/// Those records used TRM1's pre-trailer metadata identity as the validation
/// subject because reconstruction did not yet carry a separate whole-object
/// digest. This function is for `evidencecheck` compatibility only; new
/// validation evidence is the whole-object format-version-3 form above.
public func makeLegacyTrainMirrorFetchValidationEvidence(
  report: TrainMirrorFetchReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  var evidence = try makeTrainMirrorFetchValidationEvidence(report: report, options: options)
  evidence.subject = TrainValidationSubjectEvidence(
    bytes: report.packageBytes, digest: report.packageDigest)
  evidence.trainPublicationLineageDigest = nil
  evidence.recoveryBootSetLineageDigest = nil
  evidence.trainPackageObject = nil
  return evidence
}

/// Construct evidence for successful catalog-selected mirror package-fetch
/// validation. The subject remains the complete retained TPK1 byte object,
/// including its digest trailer; the outcome
/// additionally binds the catalog population count and bytes, the exact
/// selected catalog entry and the catalog-bound TRM1 document that selected
/// the release. A manually joined report whose selection metadata is not the
/// metadata the package reconstruction used is rejected rather than allowed
/// to create evidence for two different discovery states.
public func makeTrainMirrorSelectedFetchValidationEvidence(
  report: TrainMirrorSelectedFetchReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  guard report.selection.metadata == report.package.metadata else {
    throw TrainValidationEvidenceError.unsupportedReport(
      "selected metadata is not the reconstructed package metadata")
  }
  guard report.selection.entry.packageDigest == report.package.packageDigest,
    report.selection.entry.packageBytes == report.package.packageBytes
  else {
    throw TrainValidationEvidenceError.unsupportedReport(
      "selected catalog entry does not bind the reconstructed package")
  }
  return try makeEvidence(
    operation: .servedMirrorSelectedFetch, report: report.package.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.package.packageBytes, digest: report.package.wholePackageDigest),
    outcomeDigest: servedMirrorSelectedFetchOutcomeDigest(report: report),
    options: options,
    trainPackageObject: TrainValidationSubjectEvidence(
      bytes: report.package.packageBytes, digest: report.package.wholePackageDigest))
}

/// Construct the historical catalog-selected mirror-fetch evidence shape for
/// exact reproduction of retained pre-version-3 records. As with explicit
/// mirror-fetch evidence, the historical subject is TRM1's pre-trailer
/// metadata identity rather than the complete package object. New validation
/// evidence is the whole-object format-version-3 form above.
public func makeLegacyTrainMirrorSelectedFetchValidationEvidence(
  report: TrainMirrorSelectedFetchReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  var evidence = try makeTrainMirrorSelectedFetchValidationEvidence(
    report: report, options: options)
  evidence.subject = TrainValidationSubjectEvidence(
    bytes: report.package.packageBytes, digest: report.package.packageDigest)
  evidence.trainPublicationLineageDigest = nil
  evidence.recoveryBootSetLineageDigest = nil
  evidence.trainPackageObject = nil
  return evidence
}

/// Construct evidence for successful complete served mirror-site validation.
/// The subject is the canonical complete document-tree transcript: catalog,
/// every metadata object and every publication object whose bytes the mirror
/// proved to serve. This is a format-version-3 population record because one
/// site can authenticate several train versions or kernel architectures; its direct
/// train fields are the first canonical catalog entry, while the population
/// digest and multi-train policy digest bind every entry.
/// `sourceRevocations` is keyed by release prefix and must reproduce every
/// source-specific TRV1 member used by validation.
public func makeTrainMirrorSiteValidationEvidence(
  report: TrainMirrorSiteReport,
  options: TrainPublicationValidationOptions,
  sourceRevocations: [String: [UInt8]] = [:]
) throws -> TrainValidationEvidence {
  guard let primary = report.trains.first else {
    throw TrainValidationEvidenceError.unsupportedReport("mirror site train population is empty")
  }
  guard let architecture = primary.kernelArchitecture else {
    throw TrainValidationEvidenceError.unsupportedReport("train kernel architecture is absent")
  }
  let population = try mirrorSiteTrainPopulation(report: report)
  let publicationLineage = try trainPublicationLineageDigest(primary)
  let policy = try validationPolicyDigest(
    options: options, trains: report.trains,
    revocationOverrides: try mirrorPopulationRevocationOverrides(
      catalog: report.catalog, sourceRevocations: sourceRevocations))
  return TrainValidationEvidence(
    operation: .servedMirrorSite, train: primary.train, kernelArchitecture: architecture,
    trust: options.trust, securityVersion: primary.securityVersion, now: options.now,
    securityFloor: options.securityFloor, trustedRootCount: UInt64(options.trustedRoots.count),
    bootDriverCount: UInt64(options.bootDrivers.count), revocationBytes: policy.revocationBytes,
    systemRoot: primary.systemRoot, kernelDigest: primary.kernelDigest,
    subject: TrainValidationSubjectEvidence(
      bytes: report.treeBytes, digest: report.treeDigest),
    outcomeDigest: servedMirrorSiteOutcomeDigest(report: report),
    policyDigest: policy.digest, trainPopulation: population,
    trainPublicationLineageDigest: publicationLineage)
}

/// Construct evidence for successful carried-media validation. The subject
/// is the canonical transcript of the exact ten train objects compared byte
/// for byte, and its outcome is bound to both the authenticated publication
/// and that transcript.
public func makeTrainRecoveryMediaValidationEvidence(
  report: TrainRecoveryMediaValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .carriedRecoveryMedia, report: report.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.mediaBytes, digest: report.mediaDigest),
    outcomeDigest: carriedMediaOutcomeDigest(report: report),
    options: options)
}

/// Construct evidence for successful bootable recovery-media validation. Its
/// subject is the canonical transcript of the recovery pair plus every train
/// object compared byte for byte, and its outcome is bound to the
/// authenticated train, recovery boot set and transcript.
public func makeBootableRecoveryMediaValidationEvidence(
  report: BootableRecoveryMediaValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .bootableRecoveryMedia, report: report.media.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.mediaBytes, digest: report.mediaDigest),
    outcomeDigest: bootableMediaArtifactOutcomeDigest(report: report),
    options: options, recoveryBootSet: report.media.bootSet)
}

/// Construct evidence for successful deterministic recovery volume-image
/// validation. The subject is the complete image byte object whose digest
/// validation accumulated while comparing it with the canonical reproduction
/// of its authenticated inputs.
public func makeBootableRecoveryVolumeImageValidationEvidence(
  report: BootableRecoveryVolumeImageValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .recoveryVolumeImage, report: report.media.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.imageBytes, digest: report.imageDigest),
    outcomeDigest: recoveryImageOutcomeDigest(
      operation: .recoveryVolumeImage, media: report.media,
      imageBytes: report.imageBytes, imageDigest: report.imageDigest),
    options: options, recoveryBootSet: report.media.bootSet)
}

/// Construct evidence for successful deterministic physical recovery
/// disk-image validation. The subject is the complete GPT disk byte object
/// whose digest validation accumulated during exact reproduction comparison.
public func makeBootableRecoveryDiskImageValidationEvidence(
  report: BootableRecoveryDiskImageValidationReport,
  options: TrainPublicationValidationOptions
) throws -> TrainValidationEvidence {
  try makeEvidence(
    operation: .recoveryDiskImage, report: report.media.train,
    subject: TrainValidationSubjectEvidence(
      bytes: report.imageBytes, digest: report.imageDigest),
    outcomeDigest: recoveryImageOutcomeDigest(
      operation: .recoveryDiskImage, media: report.media,
      imageBytes: report.imageBytes, imageDigest: report.imageDigest),
    options: options, recoveryBootSet: report.media.bootSet)
}

/// The canonical byte encoding of one validation evidence record. Records
/// constructed without lineage evidence keep legacy format version 1 or 2 so
/// existing audit artifacts reproduce byte-for-byte; records carrying exact
/// publication/recovery lineage use format version 3.
public func encodeTrainValidationEvidence(_ evidence: TrainValidationEvidence) -> [UInt8] {
  let hasLineage = evidence.trainPublicationLineageDigest != nil || evidence.recoveryBootSetLineageDigest != nil
  let version = hasLineage
    ? trainValidationEvidenceFormatVersion3
    : (evidence.trainPopulation == nil
      ? trainValidationEvidenceFormatVersion : trainValidationEvidenceFormatVersion2)
  let byteCount = hasLineage
    ? trainValidationEvidenceV3Bytes
    : (evidence.trainPopulation == nil
      ? trainValidationEvidenceBytes : trainValidationEvidenceV2Bytes)
  var bytes = [UInt8](repeating: 0, count: byteCount)
  bytes[0] = 0x54
  bytes[1] = 0x56
  bytes[2] = 0x56
  bytes[3] = 0x31
  evidenceWriteWord(&bytes, at: 4, value: version, count: 4)
  evidenceWriteWord(&bytes, at: 8, value: evidence.operation.rawValue, count: 8)
  bytes[16] = evidence.train.year
  bytes[17] = evidence.train.month
  bytes[18] = evidence.train.week
  bytes[19] = evidenceArchitectureByte(evidence.kernelArchitecture)
  bytes[20] = evidenceTrustByte(evidence.trust)
  evidenceWriteWord(&bytes, at: 24, value: evidence.securityVersion, count: 8)
  evidenceWriteWord(&bytes, at: 32, value: UInt64(bitPattern: evidence.now), count: 8)
  evidenceWriteWord(&bytes, at: 40, value: evidence.securityFloor, count: 8)
  evidenceWriteWord(&bytes, at: 48, value: evidence.trustedRootCount, count: 8)
  evidenceWriteWord(&bytes, at: 56, value: evidence.bootDriverCount, count: 8)
  evidenceWriteWord(&bytes, at: 64, value: evidence.revocationBytes, count: 8)
  evidenceWriteWord(&bytes, at: 72, value: evidence.subject.bytes, count: 8)
  evidenceCopyDigest(evidence.systemRoot, into: &bytes, at: 80)
  evidenceCopyDigest(evidence.kernelDigest, into: &bytes, at: 112)
  evidenceCopyDigest(evidence.subject.digest, into: &bytes, at: 144)
  evidenceCopyDigest(evidence.outcomeDigest, into: &bytes, at: 176)
  evidenceCopyDigest(evidence.policyDigest, into: &bytes, at: 208)
  var hash = SHA256()
  if hasLineage {
    if let population = evidence.trainPopulation {
      evidenceWriteWord(&bytes, at: 240, value: population.count, count: 8)
      evidenceCopyDigest(population.digest, into: &bytes, at: 248)
    } else if let package = evidence.trainPackageObject {
      evidenceWriteWord(&bytes, at: 240, value: package.bytes, count: 8)
      evidenceCopyDigest(package.digest, into: &bytes, at: 248)
    }
    if let publication = evidence.trainPublicationLineageDigest {
      evidenceCopyDigest(publication, into: &bytes, at: 280)
    }
    if let recovery = evidence.recoveryBootSetLineageDigest {
      evidenceCopyDigest(recovery, into: &bytes, at: 312)
    }
    bytes[0..<344].withUnsafeBytes { hash.update($0) }
    evidenceCopyDigest(hash.finish(), into: &bytes, at: 344)
  } else if let population = evidence.trainPopulation {
    evidenceWriteWord(&bytes, at: 240, value: population.count, count: 8)
    evidenceCopyDigest(population.digest, into: &bytes, at: 248)
    bytes[0..<280].withUnsafeBytes { hash.update($0) }
    evidenceCopyDigest(hash.finish(), into: &bytes, at: 280)
  } else {
    bytes[0..<248].withUnsafeBytes { hash.update($0) }
    evidenceCopyDigest(hash.finish(), into: &bytes, at: 248)
  }
  return bytes
}

/// Parse one validation evidence record, requiring exactly the fixed canonical
/// spelling of its format version, known operation, trust and architecture
/// values, zero reserved bytes and the trailing digest over every preceding
/// byte. Legacy format-version-1 single-train and format-version-2 population
/// records are accepted for reproduction; format version 3 is the canonical
/// lineage-bound form new validation emits.
public func decodeTrainValidationEvidence(_ bytes: [UInt8]) throws -> TrainValidationEvidence {
  let isVersion1Size = bytes.count == trainValidationEvidenceBytes
  let isVersion2Size = bytes.count == trainValidationEvidenceV2Bytes
  let isVersion3Size = bytes.count == trainValidationEvidenceV3Bytes
  guard isVersion1Size || isVersion2Size || isVersion3Size else {
    throw TrainValidationEvidenceError.malformedEvidence("size")
  }
  guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x56, bytes[3] == 0x31 else {
    throw TrainValidationEvidenceError.malformedEvidence("magic")
  }
  let version = bytes.withUnsafeBytes { evidenceReadWord($0, at: 4, count: 4) }
  guard
    (isVersion1Size && version == trainValidationEvidenceFormatVersion)
      || (isVersion2Size && version == trainValidationEvidenceFormatVersion2)
      || (isVersion3Size && version == trainValidationEvidenceFormatVersion3)
  else {
    throw TrainValidationEvidenceError.malformedEvidence("format version")
  }
  try bytes.withUnsafeBytes { raw in
    for index in [21, 22, 23] where raw[index] != 0 {
      throw TrainValidationEvidenceError.malformedEvidence("non-canonical reserved bytes")
    }
    if isVersion1Size {
      for index in 240..<248 where raw[index] != 0 {
        throw TrainValidationEvidenceError.malformedEvidence("non-canonical reserved bytes")
      }
    }
  }
  let coveredBytes = isVersion1Size ? 248 : (isVersion2Size ? 280 : 344)
  let trailerOffset = coveredBytes
  var hash = SHA256()
  bytes[0..<coveredBytes].withUnsafeBytes { hash.update($0) }
  let stored = bytes.withUnsafeBytes { Digest256($0, at: trailerOffset) }
  guard hash.finish() == stored else { throw TrainValidationEvidenceError.evidenceDigestMismatch }
  let fields = bytes.withUnsafeBytes { raw -> (
    UInt64, UInt8, UInt8, UInt8, UInt8, UInt8, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) in
    (
      evidenceReadWord(raw, at: 8, count: 8), raw[16], raw[17], raw[18], raw[19], raw[20],
      evidenceReadWord(raw, at: 24, count: 8), evidenceReadWord(raw, at: 32, count: 8),
      evidenceReadWord(raw, at: 40, count: 8), evidenceReadWord(raw, at: 48, count: 8),
      evidenceReadWord(raw, at: 56, count: 8), evidenceReadWord(raw, at: 64, count: 8),
      evidenceReadWord(raw, at: 72, count: 8)
    )
  }
  guard let operation = TrainValidationEvidenceOperation(rawValue: fields.0) else {
    throw TrainValidationEvidenceError.malformedEvidence("operation")
  }
  let populationOperation = operation == .mirrorRelease || operation == .servedMirrorSite
  let encodedPopulationCount = (isVersion2Size || isVersion3Size)
    ? bytes.withUnsafeBytes { evidenceReadWord($0, at: 240, count: 8) }
    : 0
  let hasPopulationShape = isVersion2Size
    || (isVersion3Size && populationOperation && encodedPopulationCount != 0)
  guard populationOperation == hasPopulationShape else {
    throw TrainValidationEvidenceError.malformedEvidence("train population format")
  }
  guard let train = TarwinTrainVersion(year: fields.1, month: fields.2, week: fields.3) else {
    throw TrainValidationEvidenceError.malformedEvidence("train version")
  }
  guard let architecture = evidenceArchitecture(fields.4) else {
    throw TrainValidationEvidenceError.malformedEvidence("kernel architecture")
  }
  guard let trust = evidenceTrust(fields.5) else {
    throw TrainValidationEvidenceError.malformedEvidence("trust class")
  }
  let digests = bytes.withUnsafeBytes { raw -> (Digest256, Digest256, Digest256, Digest256, Digest256) in
    (
      Digest256(raw, at: 80), Digest256(raw, at: 112), Digest256(raw, at: 144),
      Digest256(raw, at: 176), Digest256(raw, at: 208)
    )
  }
  var population: TrainValidationTrainPopulation?
  var packageObject: TrainValidationSubjectEvidence?
  var publicationLineage: Digest256?
  var recoveryLineage: Digest256?
  if isVersion2Size || isVersion3Size {
    let populationFields = bytes.withUnsafeBytes { raw -> (UInt64, Digest256) in
      (evidenceReadWord(raw, at: 240, count: 8), Digest256(raw, at: 248))
    }
    if isVersion2Size, populationFields.0 == 0 {
      throw TrainValidationEvidenceError.malformedEvidence("train population count")
    }
    if populationFields.0 != 0 {
      guard !populationFields.1.isZero else {
        throw TrainValidationEvidenceError.malformedEvidence("train population binding")
      }
      if isVersion2Size || populationOperation {
        guard populationFields.0 <= UInt64(trainReleaseCatalogMaximumEntries) else {
          throw TrainValidationEvidenceError.malformedEvidence("train population binding")
        }
        population = TrainValidationTrainPopulation(
          count: populationFields.0, digest: populationFields.1)
      } else {
        packageObject = TrainValidationSubjectEvidence(
          bytes: populationFields.0, digest: populationFields.1)
      }
    } else if !populationFields.1.isZero {
      throw TrainValidationEvidenceError.malformedEvidence("train population binding")
    }
  }
  if isVersion3Size, !populationOperation {
    if operationConsumesTrainPackageObject(operation) {
      guard packageObject != nil else {
        throw TrainValidationEvidenceError.malformedEvidence("train package object")
      }
    } else {
      guard packageObject == nil else {
        throw TrainValidationEvidenceError.malformedEvidence("train package object")
      }
    }
  }
  if isVersion3Size {
    let lineage = bytes.withUnsafeBytes { raw -> (Digest256, Digest256) in
      (Digest256(raw, at: 280), Digest256(raw, at: 312))
    }
    guard !lineage.0.isZero else {
      throw TrainValidationEvidenceError.malformedEvidence("train publication lineage")
    }
    publicationLineage = lineage.0
    let expectsRecovery = operationAuthenticatesRecoveryBootSet(operation)
    if expectsRecovery {
      guard !lineage.1.isZero else {
        throw TrainValidationEvidenceError.malformedEvidence("recovery boot-set lineage")
      }
      recoveryLineage = lineage.1
    } else if !lineage.1.isZero {
      throw TrainValidationEvidenceError.malformedEvidence("recovery boot-set lineage")
    }
  }
  return TrainValidationEvidence(
    operation: operation, train: train, kernelArchitecture: architecture, trust: trust,
    securityVersion: fields.6, now: Int64(bitPattern: fields.7), securityFloor: fields.8,
    trustedRootCount: fields.9, bootDriverCount: fields.10, revocationBytes: fields.11,
    systemRoot: digests.0, kernelDigest: digests.1,
    subject: TrainValidationSubjectEvidence(bytes: fields.12, digest: digests.2),
    outcomeDigest: digests.3, policyDigest: digests.4, trainPopulation: population,
    trainPublicationLineageDigest: publicationLineage, recoveryBootSetLineageDigest: recoveryLineage,
    trainPackageObject: packageObject)
}

/// Whether one public evidence value is exactly representable as canonical
/// TVV. The operation determines whether the population extension is
/// required or forbidden, so encode-then-decode is the complete shape check
/// rather than a digest-only comparison.
func canonicalTrainValidationEvidence(
  _ evidence: TrainValidationEvidence, encoded: [UInt8]
) -> Bool {
  guard let decoded = try? decodeTrainValidationEvidence(encoded) else { return false }
  return decoded == evidence
}

func canonicalTrainValidationEvidence(_ evidence: TrainValidationEvidence) -> Bool {
  canonicalTrainValidationEvidence(evidence, encoded: encodeTrainValidationEvidence(evidence))
}

/// Write one validation evidence artifact through the package's durability-
/// ordered atomic output boundary. The output must not already exist. A
/// manually constructed value whose operation and train-population shape are
/// not canonical TVV is refused before the output namespace is touched.
public func emitTrainValidationEvidence(
  _ evidence: TrainValidationEvidence, output: String
) throws {
  guard canonicalTrainValidationEvidence(evidence) else {
    throw TrainValidationEvidenceError.malformedEvidence("train population format")
  }
  var file: AtomicFileOutput
  do { file = try openAtomicFileOutput(output) }
  catch AtomicOutputError.conflict { throw TrainValidationEvidenceError.outputConflict(output) }
  catch { throw TrainValidationEvidenceError.unwritable(output) }
  do {
    try file.handle.write(contentsOf: Data(encodeTrainValidationEvidence(evidence)))
    try file.finish()
  } catch {
    file.abandon()
    if let error = error as? TrainValidationEvidenceError { throw error }
    throw TrainValidationEvidenceError.unwritable(output)
  }
}

/// Read and decode one validation evidence artifact. Input is bounded before
/// allocation to one byte past the largest canonical record, so a foreign large
/// file cannot become a memory-sized input merely because it carries a TVV
/// prefix; suffix or truncated bytes are malformed.
public func verifyTrainValidationEvidence(path: String) throws -> TrainValidationEvidence {
  try decodeTrainValidationEvidence(readBoundedSmallObject(
    path: path, maximumBytes: trainValidationEvidenceV3Bytes,
    unreadable: { TrainValidationEvidenceError.unreadable($0) },
    oversized: { TrainValidationEvidenceError.malformedEvidence("size") }))
}

/// Require a retained evidence artifact to decode and reproduce exactly the
/// evidence constructed by a fresh validation of the same subject and policy.
@discardableResult
public func checkTrainValidationEvidence(
  path: String, expected: TrainValidationEvidence
) throws -> TrainValidationEvidence {
  let actual = try verifyTrainValidationEvidence(path: path)
  guard actual == expected else {
    throw TrainValidationEvidenceError.evidenceMismatch(path)
  }
  return actual
}
