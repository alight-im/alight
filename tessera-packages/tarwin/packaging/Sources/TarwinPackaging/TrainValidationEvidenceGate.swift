import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority

// Validation evidence-set gates: TVE1 binds which TVV records were retained,
// but the container alone does not answer the release-gate question "are
// these exactly the operations this channel requires, and do they describe
// one train under one policy?". The gate evaluation in this file adds that
// semantic boundary without inventing another artifact format. The immutable
// artifact remains TVE1; a caller supplies the exact operation population the
// channel requires and receives either a typed refusal or one coherent report.
//
// The exactness rule is deliberate. An omitted operation is not evidence, an
// additional operation is not harmless because it may be the stale half of a
// changed pipeline, and two different successful validations of the same
// operation are ambiguous rather than redundant. Because policy digests
// already frame the exact ordered roots, trust class, revocation members,
// boot drivers, validation instant and security floor, equality of that one
// digest is the cross-operation policy test. The directly inspectable train
// facts are still compared as well so a malformed construction cannot hide a
// semantic disagreement behind a collision-resistant digest input assembled
// by different code.
//
// This gate is for one release train. Population evidence for a mirror that
// publishes exactly one train is admitted because its first-train fields are
// that train. Evidence whose population binding covers more than one train is
// rejected rather than flattened: the mirror's release-prefix population is a
// different gate contract and must not be mistaken for a single-train release
// family validation.

/// The first way an evidence-set gate evaluation fails its contract.
public enum TrainValidationEvidenceGateError: Error, Equatable, CustomStringConvertible {
  /// The caller supplied no required operation, or one operation more than
  /// once. Gate requirements are part of release automation policy and are
  /// never inferred from whatever evidence happens to be present.
  case malformedRequirement(String)
  /// A required validation operation has no record in the evidence set.
  case missingOperation(TrainValidationEvidenceOperation)
  /// The set contains an operation the exact gate did not require.
  case unexpectedOperation(TrainValidationEvidenceOperation)
  /// Two different records attest the same operation. Exact duplicate bytes
  /// cannot reach this check because TVE1 rejects them structurally.
  case conflictingOperation(TrainValidationEvidenceOperation)
  /// A record covers a multi-train mirror population and therefore cannot be
  /// evidence for this single-train release gate.
  case multiTrainPopulation(TrainValidationEvidenceOperation)
  /// A manually supplied in-memory record cannot itself round-trip as
  /// canonical TVV. Structurally decoded artifacts never reach this case;
  /// it prevents the public value constructors from bypassing the artifact
  /// contract when evaluating a mutable in-memory set directly.
  case nonCanonicalEvidence(TrainValidationEvidenceOperation)
  /// The local and served mirror records bind different train populations.
  case inconsistentTrainPopulation(TrainValidationEvidenceOperation)
  /// A record predates or omits the exact lineage binding needed to prove
  /// that independent validations describe the same artifact family.
  case missingLineage(TrainValidationEvidenceOperation)
  /// Exact authenticated train-publication lineage differs between operations.
  case inconsistentTrainPublicationLineage
  /// Exact recovery boot-set object lineage differs between operations that
  /// authenticate a recovery pair.
  case inconsistentRecoveryBootSetLineage
  /// Exact TPK1 package object evidence differs between package-consuming
  /// operations. This rejects mixing canonical format-version-1 and
  /// format-version-2 containers merely because their extracted publications
  /// are byte-identical.
  case inconsistentTrainPackageObject
  /// Local and served mirror evidence do not bind the same complete document
  /// tree transcript.
  case inconsistentMirrorSubjects
  /// Direct train facts differ between operations in the retained population.
  case inconsistentTrainFacts(String)
  /// The validation policy digest differs between operations. The digest is
  /// canonical evidence of roots, trust, revocations, boot drivers, instant
  /// and security floor, so inequality means the validations are not one gate
  /// even when their printable fields happen to agree.
  case inconsistentPolicy
  /// The evidence set itself is empty or malformed in a way the structural
  /// decoder did not already prevent.
  case emptyEvidenceSet

  public var description: String {
    switch self {
    case .malformedRequirement(let detail): return "malformed validation evidence gate requirement: \(detail)"
    case .missingOperation(let operation):
      return "validation evidence gate misses \(trainValidationEvidenceOperationToken(operation))"
    case .unexpectedOperation(let operation):
      return "validation evidence gate has unexpected \(trainValidationEvidenceOperationToken(operation))"
    case .conflictingOperation(let operation):
      return "validation evidence gate has conflicting \(trainValidationEvidenceOperationToken(operation)) records"
    case .multiTrainPopulation(let operation):
      return "validation evidence gate cannot use multi-train \(trainValidationEvidenceOperationToken(operation)) evidence"
    case .nonCanonicalEvidence(let operation):
      return "validation evidence gate has non-canonical \(trainValidationEvidenceOperationToken(operation)) evidence"
    case .inconsistentTrainPopulation(let operation):
      return "validation evidence gate has inconsistent \(trainValidationEvidenceOperationToken(operation)) train population evidence"
    case .missingLineage(let operation):
      return "validation evidence gate misses exact lineage in \(trainValidationEvidenceOperationToken(operation))"
    case .inconsistentTrainPublicationLineage:
      return "validation evidence gate train publication lineages differ"
    case .inconsistentRecoveryBootSetLineage:
      return "validation evidence gate recovery boot-set lineages differ"
    case .inconsistentTrainPackageObject:
      return "validation evidence gate train package objects differ"
    case .inconsistentMirrorSubjects:
      return "validation evidence gate mirror document-tree subjects differ"
    case .inconsistentTrainFacts(let detail): return "validation evidence gate train facts differ: \(detail)"
    case .inconsistentPolicy: return "validation evidence gate installation policies differ"
    case .emptyEvidenceSet: return "validation evidence gate has an empty evidence set"
    }
  }
}

/// The coherent single-train release facts established by an exact evidence
/// operation population. The report contains no filenames: TVV and TVE1 are
/// canonical artifact formats, and audit identity comes from their bytes and
/// digests rather than host paths.
public struct TrainValidationEvidenceGateReport: Equatable {
  /// Operations present exactly once, sorted by their stable operation number.
  public var operations: [TrainValidationEvidenceOperation]
  public var train: TarwinTrainVersion
  public var kernelArchitecture: KernelImageArchitecture
  public var trust: InstallationTrust
  public var securityVersion: UInt64
  public var now: Int64
  public var securityFloor: UInt64
  public var trustedRootCount: UInt64
  public var bootDriverCount: UInt64
  public var systemRoot: Digest256
  public var kernelDigest: Digest256
  /// The exact authenticated publication object-tree lineage shared by every operation.
  public var trainPublicationLineageDigest: Digest256
  /// The exact recovery boot-set object lineage shared by every operation that
  /// authenticates a recovery pair, if the population contains one.
  public var recoveryBootSetLineageDigest: Digest256?
  /// The exact TPK1 package object shared by every package-consuming operation,
  /// if the population contains one. Direct publication-only evidence does not
  /// establish this container identity.
  public var trainPackageObject: TrainValidationSubjectEvidence?
  /// The canonical installation-policy digest shared by every operation.
  public var policyDigest: Digest256

  public init(
    operations: [TrainValidationEvidenceOperation], train: TarwinTrainVersion,
    kernelArchitecture: KernelImageArchitecture, trust: InstallationTrust,
    securityVersion: UInt64, now: Int64, securityFloor: UInt64,
    trustedRootCount: UInt64, bootDriverCount: UInt64,
    systemRoot: Digest256, kernelDigest: Digest256,
    trainPublicationLineageDigest: Digest256, recoveryBootSetLineageDigest: Digest256?,
    trainPackageObject: TrainValidationSubjectEvidence? = nil, policyDigest: Digest256
  ) {
    self.operations = operations
    self.train = train
    self.kernelArchitecture = kernelArchitecture
    self.trust = trust
    self.securityVersion = securityVersion
    self.now = now
    self.securityFloor = securityFloor
    self.trustedRootCount = trustedRootCount
    self.bootDriverCount = bootDriverCount
    self.systemRoot = systemRoot
    self.kernelDigest = kernelDigest
    self.trainPublicationLineageDigest = trainPublicationLineageDigest
    self.recoveryBootSetLineageDigest = recoveryBootSetLineageDigest
    self.trainPackageObject = trainPackageObject
    self.policyDigest = policyDigest
  }
}

/// The coherent mirror-channel facts established when local pre-upload
/// mirror-release validation and served post-upload mirror-site validation
/// cover the same catalog train population under the same installation
/// policy. `firstTrain` is the first catalog train exactly as TVV exposes it;
/// the population digest, exact first-publication lineage and complete
/// document-tree subject bind every train and object rather than a sample.
public struct TrainMirrorValidationEvidenceGateReport: Equatable {
  public var trainPopulation: TrainValidationTrainPopulation
  public var firstTrain: TarwinTrainVersion
  public var kernelArchitecture: KernelImageArchitecture
  public var securityVersion: UInt64
  public var now: Int64
  public var securityFloor: UInt64
  public var systemRoot: Digest256
  public var kernelDigest: Digest256
  /// Exact first-publication object-tree lineage shared by local and served evidence.
  public var trainPublicationLineageDigest: Digest256
  /// Exact complete mirror document-tree transcript evidence shared by both operations.
  public var documentTree: TrainValidationSubjectEvidence
  public var policyDigest: Digest256

  public init(
    trainPopulation: TrainValidationTrainPopulation, firstTrain: TarwinTrainVersion,
    kernelArchitecture: KernelImageArchitecture, securityVersion: UInt64,
    now: Int64, securityFloor: UInt64, systemRoot: Digest256,
    kernelDigest: Digest256, trainPublicationLineageDigest: Digest256,
    documentTree: TrainValidationSubjectEvidence, policyDigest: Digest256
  ) {
    self.trainPopulation = trainPopulation
    self.firstTrain = firstTrain
    self.kernelArchitecture = kernelArchitecture
    self.securityVersion = securityVersion
    self.now = now
    self.securityFloor = securityFloor
    self.systemRoot = systemRoot
    self.kernelDigest = kernelDigest
    self.trainPublicationLineageDigest = trainPublicationLineageDigest
    self.documentTree = documentTree
    self.policyDigest = policyDigest
  }
}

/// The stable machine-facing token for one validation operation. These
/// spellings are command-line and automation contract, not presentation copy;
/// they avoid embedding spaces or platform-specific capitalisation in release
/// pipeline configuration.
public func trainValidationEvidenceOperationToken(
  _ operation: TrainValidationEvidenceOperation
) -> String {
  switch operation {
  case .trainPackage: return "train-package"
  case .releaseLayout: return "release-layout"
  case .macOSArchive: return "macos-archive"
  case .macOSDiskImage: return "macos-disk-image"
  case .releaseBundle: return "release-bundle"
  case .recoveryVolumeImage: return "recovery-volume-image"
  case .recoveryDiskImage: return "recovery-disk-image"
  case .mirrorLayout: return "mirror-layout"
  case .carriedRecoveryMedia: return "carried-recovery-media"
  case .bootableRecoveryMedia: return "bootable-recovery-media"
  case .mirrorRelease: return "mirror-release"
  case .servedMirrorPayload: return "served-mirror-payload"
  case .servedMirrorDiscovery: return "served-mirror-discovery"
  case .servedMirrorSite: return "served-mirror-site"
  case .servedMirrorFetch: return "served-mirror-fetch"
  case .servedMirrorSelectedFetch: return "served-mirror-selected-fetch"
  case .trainPublication: return "train-publication"
  }
}

/// Parse the stable machine-facing spelling of a validation operation.
/// Unknown spellings are nil rather than coerced to a nearby operation.
public func parseTrainValidationEvidenceOperation(
  token: String
) -> TrainValidationEvidenceOperation? {
  switch token {
  case "train-package": return .trainPackage
  case "release-layout": return .releaseLayout
  case "macos-archive": return .macOSArchive
  case "macos-disk-image": return .macOSDiskImage
  case "release-bundle": return .releaseBundle
  case "recovery-volume-image": return .recoveryVolumeImage
  case "recovery-disk-image": return .recoveryDiskImage
  case "mirror-layout": return .mirrorLayout
  case "carried-recovery-media": return .carriedRecoveryMedia
  case "bootable-recovery-media": return .bootableRecoveryMedia
  case "mirror-release": return .mirrorRelease
  case "served-mirror-payload": return .servedMirrorPayload
  case "served-mirror-discovery": return .servedMirrorDiscovery
  case "served-mirror-site": return .servedMirrorSite
  case "served-mirror-fetch": return .servedMirrorFetch
  case "served-mirror-selected-fetch": return .servedMirrorSelectedFetch
  case "train-publication": return .trainPublication
  default: return nil
  }
}

private func sameTrainFacts(
  _ first: TrainValidationEvidence, _ second: TrainValidationEvidence
) -> String? {
  if first.train != second.train { return "train" }
  if first.kernelArchitecture != second.kernelArchitecture { return "kernel architecture" }
  if first.securityVersion != second.securityVersion { return "security version" }
  if first.systemRoot != second.systemRoot { return "target system root" }
  if first.kernelDigest != second.kernelDigest { return "kernel digest" }
  if first.trust != second.trust { return "trust class" }
  if first.now != second.now { return "validation instant" }
  if first.securityFloor != second.securityFloor { return "security floor" }
  if first.trustedRootCount != second.trustedRootCount { return "trusted-root count" }
  if first.bootDriverCount != second.bootDriverCount { return "boot-driver count" }
  if first.revocationBytes != second.revocationBytes { return "effective revocation byte count" }
  return nil
}

/// Evaluate whether one decoded TVE1 population is exactly the validation
/// operation population a single-train release gate requires.
///
/// The check is total and exact:
///
/// - every required operation must be present exactly once;
/// - no other operation may be present;
/// - multi-train mirror population evidence is refused;
/// - catalog-bearing one-train records must attest the same release-prefix
///   train population rather than merely the same printable first-train facts;
/// - train, architecture, target root, kernel digest, security facts and the
///   canonical policy digest must agree across every operation.
///
/// `requiredOperations` is policy supplied by the release channel. The order
/// of that array does not matter, but duplicates are malformed because an
/// exact contract cannot need the same evidence twice. The returned operation
/// list is canonical numeric operation order regardless of input order or
/// TVE1 canonical byte order.
@discardableResult
public func validateTrainValidationEvidenceGate(
  set: TrainValidationEvidenceSet,
  requiredOperations: [TrainValidationEvidenceOperation]
) throws -> TrainValidationEvidenceGateReport {
  guard !requiredOperations.isEmpty else {
    throw TrainValidationEvidenceGateError.malformedRequirement("empty operation population")
  }
  var required: [UInt64: TrainValidationEvidenceOperation] = [:]
  required.reserveCapacity(requiredOperations.count)
  for operation in requiredOperations {
    guard required[operation.rawValue] == nil else {
      throw TrainValidationEvidenceGateError.malformedRequirement(
        "duplicate \(trainValidationEvidenceOperationToken(operation))")
    }
    required[operation.rawValue] = operation
  }
  guard let first = set.evidence.first else {
    throw TrainValidationEvidenceGateError.emptyEvidenceSet
  }

  var present: [UInt64: TrainValidationEvidence] = [:]
  present.reserveCapacity(set.evidence.count)
  var publicationLineage: Digest256?
  var recoveryLineage: Digest256?
  var packageObject: TrainValidationSubjectEvidence?
  var trainPopulation: TrainValidationTrainPopulation?
  for evidence in set.evidence {
    guard canonicalTrainValidationEvidence(evidence) else {
      throw TrainValidationEvidenceGateError.nonCanonicalEvidence(evidence.operation)
    }
    guard required[evidence.operation.rawValue] != nil else {
      throw TrainValidationEvidenceGateError.unexpectedOperation(evidence.operation)
    }
    guard present[evidence.operation.rawValue] == nil else {
      throw TrainValidationEvidenceGateError.conflictingOperation(evidence.operation)
    }
    if let population = evidence.trainPopulation {
      guard population.count == 1 else {
        throw TrainValidationEvidenceGateError.multiTrainPopulation(evidence.operation)
      }
      if let established = trainPopulation {
        // One-train catalog evidence is admissible in this artifact-family
        // gate only when every catalog-bearing operation attests the same
        // release-prefix population. Equal first-train facts alone would
        // still allow local and served mirror evidence to describe different
        // catalog namespaces.
        guard established == population else {
          throw TrainValidationEvidenceGateError.inconsistentTrainPopulation(evidence.operation)
        }
      } else {
        trainPopulation = population
      }
    }
    guard let evidencePublicationLineage = evidence.trainPublicationLineageDigest else {
      throw TrainValidationEvidenceGateError.missingLineage(evidence.operation)
    }
    if let established = publicationLineage {
      guard established == evidencePublicationLineage else {
        throw TrainValidationEvidenceGateError.inconsistentTrainPublicationLineage
      }
    } else {
      publicationLineage = evidencePublicationLineage
    }
    if let evidenceRecoveryLineage = evidence.recoveryBootSetLineageDigest {
      if let established = recoveryLineage {
        guard established == evidenceRecoveryLineage else {
          throw TrainValidationEvidenceGateError.inconsistentRecoveryBootSetLineage
        }
      } else {
        recoveryLineage = evidenceRecoveryLineage
      }
    }
    if operationAuthenticatesRecoveryBootSet(evidence.operation),
      evidence.recoveryBootSetLineageDigest == nil
    {
      throw TrainValidationEvidenceGateError.missingLineage(evidence.operation)
    }
    if operationConsumesTrainPackageObject(evidence.operation) {
      guard let evidencePackageObject = evidence.trainPackageObject else {
        throw TrainValidationEvidenceGateError.missingLineage(evidence.operation)
      }
      if let established = packageObject {
        guard established == evidencePackageObject else {
          throw TrainValidationEvidenceGateError.inconsistentTrainPackageObject
        }
      } else {
        packageObject = evidencePackageObject
      }
    }
    if let disagreement = sameTrainFacts(first, evidence) {
      throw TrainValidationEvidenceGateError.inconsistentTrainFacts(disagreement)
    }
    guard first.policyDigest == evidence.policyDigest else {
      throw TrainValidationEvidenceGateError.inconsistentPolicy
    }
    present[evidence.operation.rawValue] = evidence
  }
  for operation in requiredOperations where present[operation.rawValue] == nil {
    throw TrainValidationEvidenceGateError.missingOperation(operation)
  }

  guard let publicationLineage else {
    throw TrainValidationEvidenceGateError.emptyEvidenceSet
  }
  return TrainValidationEvidenceGateReport(
    operations: present.values.sorted { $0.operation.rawValue < $1.operation.rawValue }
      .map(\.operation),
    train: first.train, kernelArchitecture: first.kernelArchitecture,
    trust: first.trust, securityVersion: first.securityVersion,
    now: first.now, securityFloor: first.securityFloor,
    trustedRootCount: first.trustedRootCount, bootDriverCount: first.bootDriverCount,
    systemRoot: first.systemRoot, kernelDigest: first.kernelDigest,
    trainPublicationLineageDigest: publicationLineage, recoveryBootSetLineageDigest: recoveryLineage,
    trainPackageObject: packageObject, policyDigest: first.policyDigest)
}

/// Read a TVE1 artifact and evaluate it as one exact single-train release
/// gate. Structural malformation remains `TrainValidationEvidenceSetError`;
/// semantic operation-population failure is `TrainValidationEvidenceGateError`.
@discardableResult
public func validateTrainValidationEvidenceGate(
  path: String, requiredOperations: [TrainValidationEvidenceOperation]
) throws -> TrainValidationEvidenceGateReport {
  try validateTrainValidationEvidenceGate(
    set: verifyTrainValidationEvidenceSet(path: path),
    requiredOperations: requiredOperations)
}

/// Evaluate the exact two-operation mirror-channel evidence boundary: one
/// local complete mirror-release validation and one served complete
/// mirror-site validation. The gate accepts single- or multi-train mirror
/// evidence, unlike the single-train artifact gate, because the catalog
/// population is itself the subject being bound. Both records must carry a
/// train-population binding, those count/digest pairs must be identical, and
/// their exact first-publication lineage, complete document-tree subject,
/// directly inspectable first-train facts and canonical installation-policy
/// digests must agree. Any missing, repeated or additional operation
/// fails closed; success means pre-upload and post-upload validation are
/// evidence of one mirror population rather than two independently valid but
/// unrelated catalog states.
@discardableResult
public func validateTrainMirrorValidationEvidenceGate(
  set: TrainValidationEvidenceSet
) throws -> TrainMirrorValidationEvidenceGateReport {
  var local: TrainValidationEvidence?
  var served: TrainValidationEvidence?
  for evidence in set.evidence {
    guard canonicalTrainValidationEvidence(evidence) else {
      throw TrainValidationEvidenceGateError.nonCanonicalEvidence(evidence.operation)
    }
    switch evidence.operation {
    case .mirrorRelease:
      guard local == nil else {
        throw TrainValidationEvidenceGateError.conflictingOperation(.mirrorRelease)
      }
      local = evidence
    case .servedMirrorSite:
      guard served == nil else {
        throw TrainValidationEvidenceGateError.conflictingOperation(.servedMirrorSite)
      }
      served = evidence
    default:
      throw TrainValidationEvidenceGateError.unexpectedOperation(evidence.operation)
    }
  }
  guard let local else { throw TrainValidationEvidenceGateError.missingOperation(.mirrorRelease) }
  guard let served else { throw TrainValidationEvidenceGateError.missingOperation(.servedMirrorSite) }
  guard let localPopulation = local.trainPopulation, localPopulation.count != 0 else {
    throw TrainValidationEvidenceGateError.inconsistentTrainPopulation(.mirrorRelease)
  }
  guard let servedPopulation = served.trainPopulation, servedPopulation.count != 0 else {
    throw TrainValidationEvidenceGateError.inconsistentTrainPopulation(.servedMirrorSite)
  }
  guard localPopulation == servedPopulation else {
    throw TrainValidationEvidenceGateError.inconsistentTrainPopulation(.servedMirrorSite)
  }
  guard let localPublicationLineage = local.trainPublicationLineageDigest else {
    throw TrainValidationEvidenceGateError.missingLineage(.mirrorRelease)
  }
  guard let servedPublicationLineage = served.trainPublicationLineageDigest else {
    throw TrainValidationEvidenceGateError.missingLineage(.servedMirrorSite)
  }
  guard localPublicationLineage == servedPublicationLineage else {
    throw TrainValidationEvidenceGateError.inconsistentTrainPublicationLineage
  }
  guard local.subject == served.subject else {
    throw TrainValidationEvidenceGateError.inconsistentMirrorSubjects
  }
  if let disagreement = sameTrainFacts(local, served) {
    throw TrainValidationEvidenceGateError.inconsistentTrainFacts(disagreement)
  }
  guard local.policyDigest == served.policyDigest else {
    throw TrainValidationEvidenceGateError.inconsistentPolicy
  }
  return TrainMirrorValidationEvidenceGateReport(
    trainPopulation: localPopulation, firstTrain: local.train,
    kernelArchitecture: local.kernelArchitecture, securityVersion: local.securityVersion,
    now: local.now, securityFloor: local.securityFloor,
    systemRoot: local.systemRoot, kernelDigest: local.kernelDigest,
    trainPublicationLineageDigest: localPublicationLineage, documentTree: local.subject,
    policyDigest: local.policyDigest)
}

/// Read a TVE1 artifact and evaluate the exact local/served mirror-population
/// evidence gate. Structural malformation remains
/// `TrainValidationEvidenceSetError`; semantic population failure is
/// `TrainValidationEvidenceGateError`.
@discardableResult
public func validateTrainMirrorValidationEvidenceGate(
  path: String
) throws -> TrainMirrorValidationEvidenceGateReport {
  try validateTrainMirrorValidationEvidenceGate(
    set: verifyTrainValidationEvidenceSet(path: path))
}
