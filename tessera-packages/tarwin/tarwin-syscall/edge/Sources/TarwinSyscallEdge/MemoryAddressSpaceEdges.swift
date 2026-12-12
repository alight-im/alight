import TarwinSyscallExact

/// Exact mutable-evidence edges of the Memory address-space control calls
/// after the fixed operand validation of `MemoryAddressEdges`: `Memory.unmap`,
/// `Memory.protect`, `Memory.reserve` and `Memory.query`. The backing-commitment
/// pair is deliberately outside this file because `MemoryCommitmentWireEdges`
/// already owns its two-pass walk. These plans bind ordering a direct trap
/// issuer can observe: translation revocation before metadata mutation, dynamic
/// placement before reservation insertion and query record publication only
/// after complete in-kernel construction. The AVL/reverse-index machinery,
/// architecture page-table operations and backing providers remain memory
/// implementation evidence.

/// Whether one architecture translation-revocation operation finished its
/// shootdown before the memory metadata edge continued. A failure never
/// mutates the metadata whose revocation was required, but a revocation that
/// already completed cannot be recalled by a later metadata refusal.
public enum MemoryTranslationEvidence: Equatable, Sendable {
  case completed
  case failed
}

/// One contiguous mapping fragment consumed by a range walk. The oracle does
/// not model virtual addresses because the fixed wire edge has already made
/// the range exact; fragments are in ascending range order and a shortage of
/// bytes after them is a hole. Rights are the authority ceiling the original
/// map stored in the mapping record, not a fresh handle resolution.
public struct MemoryRangeFragmentEvidence: Equatable, Sendable {
  public var size: UInt64
  public var protection: MemoryProtectionWire
  public var readRight: Bool
  public var writeRight: Bool
  public var executeRight: Bool
  /// Whether the memory object record still exists when object evidence is
  /// needed. In serialized correct composition this cannot be absent, but the
  /// edge is explicit because destruction corruption must not be mistaken for
  /// an authority refusal.
  public var objectPresent: Bool
  /// Whether the object's own protection contract admits the requested
  /// protection. For writable memory this is the backing write permission;
  /// for execute it is the sealed-code requirement.
  public var objectPermitsProtection: Bool
  public init(
    size: UInt64,
    protection: MemoryProtectionWire = .readWrite,
    readRight: Bool = true,
    writeRight: Bool = true,
    executeRight: Bool = true,
    objectPresent: Bool = true,
    objectPermitsProtection: Bool = true
  ) {
    self.size = size
    self.protection = protection
    self.readRight = readRight
    self.writeRight = writeRight
    self.executeRight = executeRight
    self.objectPresent = objectPresent
    self.objectPermitsProtection = objectPermitsProtection
  }
}

private func memoryRangePieces(
  length: UInt64, fragments: [MemoryRangeFragmentEvidence]
) -> [(fragment: MemoryRangeFragmentEvidence?, byteCount: UInt64)] {
  var pieces: [(fragment: MemoryRangeFragmentEvidence?, byteCount: UInt64)] = []
  var covered: UInt64 = 0
  for fragment in fragments {
    guard covered < length else { break }
    guard fragment.size != 0 else { continue }
    let count = min(fragment.size, length - covered)
    pieces.append((fragment, count))
    covered += count
  }
  if covered < length {
    pieces.append((nil, length - covered))
  }
  return pieces
}

// MARK: - Memory.protect

/// The exact translation authority withdrawn before one protection metadata
/// mutation. No revocation is needed when permissions are unchanged or only
/// strengthened; `.all` is the full removal used when the target is `.none`.
public enum MemoryRevocationKind: Equatable, Sendable {
  case all
  case write
  case execute
  case writeOrExecute
}

public enum MemoryProtectOutcome: Equatable, Sendable {
  case changed(revocation: MemoryRevocationKind?)
  case refused(SyscallErrorCode)
}

public enum MemoryProtectStep: Equatable, Sendable {
  /// Walk the whole byte range first, requiring contiguous mapping coverage,
  /// the authority ceiling stored by map and object-state admissibility. No
  /// translation or metadata changes happen during this edge.
  case validateWholeRange
  /// Compute the exact authority loss from the validated old and new
  /// protection lattice before touching translations.
  case selectTranslationRevocation
  /// Revoke only the authorities actually lost, before metadata mutation.
  case revokeTranslations
  /// Revalidate inside the address-space transformation and split or update
  /// the mapping records. Fixed-record capacity failure here cannot recall a
  /// revocation that already completed.
  case mutateProtection
}

/// The terminal protection transformation after the provider's whole-range
/// walk. Preflight capacity failure happens before any metadata change. A
/// split inconsistency can leave completed edge splits visible as finer query
/// fragments even though no protection bit changed; validation disagreement
/// is corrupt composition evidence and likewise leaves protection unchanged.
public enum MemoryProtectMutationEvidence: Equatable, Sendable {
  case mutated
  case capacityUnavailable
  case splitIncomplete(completedSplits: Int)
  case validationDisagreed
}

public struct MemoryProtectMutableEvidence: Equatable, Sendable {
  public var fragments: [MemoryRangeFragmentEvidence]
  public var revocation: MemoryTranslationEvidence
  public var mutation: MemoryProtectMutationEvidence

  public init(
    fragments: [MemoryRangeFragmentEvidence],
    revocation: MemoryTranslationEvidence = .completed,
    mutation: MemoryProtectMutationEvidence = .mutated
  ) {
    self.fragments = fragments
    self.revocation = revocation
    self.mutation = mutation
  }
}

public struct MemoryProtectPlan: Equatable, Sendable {
  public var outcome: MemoryProtectOutcome
  /// The authority withdrawal that completed before a refusal. This is nil
  /// for validation refusals, for a failed shootdown and whenever the exact
  /// protection change required no withdrawal.
  public var translationsRevoked: MemoryRevocationKind?
  /// Edge splits that completed before a failed transformation. Splitting is
  /// permission-preserving but visible through later query fragmentation.
  public var splitRecordsOnFailure: Int
  public var steps: [MemoryProtectStep]

  public init(
    outcome: MemoryProtectOutcome,
    translationsRevoked: MemoryRevocationKind? = nil,
    splitRecordsOnFailure: Int = 0,
    steps: [MemoryProtectStep]
  ) {
    self.outcome = outcome
    self.translationsRevoked = translationsRevoked
    self.splitRecordsOnFailure = splitRecordsOnFailure
    self.steps = steps
  }
}

private func memoryProtectValidationError(
  target: MemoryProtectionWire, fragment: MemoryRangeFragmentEvidence?
) -> SyscallErrorCode? {
  guard let fragment else { return .notFound }
  if target != .none && !fragment.readRight { return .accessDenied }
  if target == .readWrite && !fragment.writeRight { return .accessDenied }
  if target == .readExecute && !fragment.executeRight { return .accessDenied }
  guard fragment.objectPresent else { return .internal }
  if (target == .readWrite || target == .readExecute) && !fragment.objectPermitsProtection {
    return .accessDenied
  }
  return nil
}

/// Evaluate `Memory.protect` after fixed protection and range validation.
/// Coverage and authority are proved over the complete range before any
/// translation is revoked, and metadata mutation is the final edge. The
/// returned revocation is exactly the authority withdrawal needed by the
/// validated old mapping state, not every bit absent from the target.
public func assessMemoryProtectWire(
  length: UInt64, target: MemoryProtectionWire,
  evidence: MemoryProtectMutableEvidence
) -> MemoryProtectPlan {
  var steps: [MemoryProtectStep] = [.validateWholeRange]
  var completedRevocation: MemoryRevocationKind? = nil
  func finish(_ outcome: MemoryProtectOutcome, splitRecords: Int = 0) -> MemoryProtectPlan {
    MemoryProtectPlan(
      outcome: outcome,
      translationsRevoked: completedRevocation,
      splitRecordsOnFailure: splitRecords,
      steps: steps)
  }

  var hadAccess = false
  var withdrawWrite = false
  var withdrawExecute = false
  var covered: UInt64 = 0
  for piece in memoryRangePieces(length: length, fragments: evidence.fragments) {
    if let error = memoryProtectValidationError(target: target, fragment: piece.fragment) {
      return finish(.refused(error))
    }
    guard let fragment = piece.fragment else { return finish(.refused(.notFound)) }
    if fragment.protection != .none { hadAccess = true }
    if fragment.protection == .readWrite && target != .readWrite { withdrawWrite = true }
    if fragment.protection == .readExecute && target != .readExecute { withdrawExecute = true }
    covered += piece.byteCount
    guard covered < length else { break }
  }
  guard covered == length else { return finish(.refused(.notFound)) }

  steps.append(.selectTranslationRevocation)
  let revocation: MemoryRevocationKind?
  if target == .none {
    revocation = hadAccess ? .all : nil
  } else {
    switch (withdrawWrite, withdrawExecute) {
    case (false, false): revocation = nil
    case (true, false): revocation = .write
    case (false, true): revocation = .execute
    case (true, true): revocation = .writeOrExecute
    }
  }

  if revocation != nil {
    steps.append(.revokeTranslations)
    guard evidence.revocation == .completed else { return finish(.refused(.outOfMemory)) }
    completedRevocation = revocation
  }
  steps.append(.mutateProtection)
  switch evidence.mutation {
  case .mutated:
    return finish(.changed(revocation: revocation))
  case .capacityUnavailable, .validationDisagreed:
    return finish(.refused(.outOfMemory))
  case .splitIncomplete(let completedSplits):
    return finish(.refused(.outOfMemory), splitRecords: completedSplits)
  }
}

// MARK: - Memory.unmap

/// The result of the one metadata transformation of `Memory.unmap`. The
/// transformation proves reservation-split and mapping-edge capacity before
/// mutation. Edge splitting is permission-preserving but visible through
/// later query fragmentation; a corrupt partial fragment or a reservation
/// slot inconsistency after the mapping walk can leave mappings permanently
/// removed even though the syscall refuses. These cases are explicit because
/// neither is rolled back.
public enum MemoryUnmapTransformEvidence: Equatable, Sendable {
  case transformed(removedMappings: Int, reservationSplit: Bool)
  case spanningReservationPreflightUnavailable
  case mappingSplitCapacityUnavailable
  case edgeSplitIncomplete(completedSplits: Int)
  case corruptPartialFragment(removedMappings: Int, completedSplits: Int)
  case reservationClaimFailedAfterUnmap(removedMappings: Int, completedSplits: Int)
}

/// Metadata damage visible after a refused unmap transformation. `none` is
/// the ordinary capacity refusal before mutation. Split-only damage preserves
/// permissions and bytes but fragments later query answers; removed mappings
/// are gone outright and their count is part of the exact ownership edge.
public enum MemoryUnmapMutationDamage: Equatable, Sendable {
  case none
  case splitOnly(Int)
  case removedMappings(Int, splitRecords: Int)
}

public enum MemoryUnmapOutcome: Equatable, Sendable {
  case unmapped(removedMappings: Int, reservationSplit: Bool)
  case refused(SyscallErrorCode, translationsRevoked: Bool)
}

public enum MemoryUnmapStep: Equatable, Sendable {
  /// Revoke every caller translation in the exact range before any mapping
  /// or reservation metadata changes.
  case revokeTranslations
  /// Validate the transformation's fixed split capacity, then unmap mappings
  /// and release the exact reservation interval in one address-space edge.
  case transformMappingsAndReservations
  /// Reap zero-byte internal objects left by the successful release. Cleanup
  /// failure is retained work for a later serialized operation, never a
  /// refusal of an unmap whose metadata already changed.
  case cleanupInternalObjects
}

/// Evaluate `Memory.unmap` after fixed range validation. Translation
/// revocation deliberately precedes metadata validation inside the address
/// space: a later fixed-capacity preflight refusal leaves records unchanged,
/// while corrupt transformation failure owns any completed splits or removed
/// mappings explicitly; none can restore already-withdrawn translations.
public func assessMemoryUnmapWire(
  revocation: MemoryTranslationEvidence,
  transform: MemoryUnmapTransformEvidence
) -> MemoryUnmapPlan {
  var steps: [MemoryUnmapStep] = [.revokeTranslations]
  func finish(
    _ outcome: MemoryUnmapOutcome,
    damage: MemoryUnmapMutationDamage = .none
  ) -> MemoryUnmapPlan {
    MemoryUnmapPlan(outcome: outcome, mutationDamage: damage, steps: steps)
  }
  guard revocation == .completed else {
    return finish(.refused(.outOfMemory, translationsRevoked: false))
  }
  steps.append(.transformMappingsAndReservations)
  switch transform {
  case .spanningReservationPreflightUnavailable, .mappingSplitCapacityUnavailable:
    return finish(.refused(.invalidArgument, translationsRevoked: true))
  case .edgeSplitIncomplete(let completedSplits):
    return finish(
      .refused(.invalidArgument, translationsRevoked: true),
      damage: .splitOnly(completedSplits))
  case .corruptPartialFragment(let removedMappings, let completedSplits):
    return finish(
      .refused(.invalidArgument, translationsRevoked: true),
      damage: .removedMappings(removedMappings, splitRecords: completedSplits))
  case .reservationClaimFailedAfterUnmap(let removedMappings, let completedSplits):
    return finish(
      .refused(.invalidArgument, translationsRevoked: true),
      damage: .removedMappings(removedMappings, splitRecords: completedSplits))
  case .transformed(let removedMappings, let reservationSplit):
    steps.append(.cleanupInternalObjects)
    return finish(.unmapped(removedMappings: removedMappings, reservationSplit: reservationSplit))
  }
}

public struct MemoryUnmapPlan: Equatable, Sendable {
  public var outcome: MemoryUnmapOutcome
  public var mutationDamage: MemoryUnmapMutationDamage
  public var steps: [MemoryUnmapStep]

  public init(
    outcome: MemoryUnmapOutcome,
    mutationDamage: MemoryUnmapMutationDamage = .none,
    steps: [MemoryUnmapStep]
  ) {
    self.outcome = outcome
    self.mutationDamage = mutationDamage
    self.steps = steps
  }
}

// MARK: - Memory.reserve

/// Which placement search produced a dynamic reservation base. A nonzero
/// hint uses only the caller floor; a zero hint first uses entropy-drawn
/// placement and then the deterministic first-fit fallback of the ordinary
/// mapping region.
public enum MemoryPlacementSource: Equatable, Sendable {
  case hint
  case drawn
  case fallback
}

public enum MemoryPlacementEvidence: Equatable, Sendable {
  case fit(base: UInt64, source: MemoryPlacementSource)
  case noFit
  case entropyUnavailable
}

public enum MemoryReservationInsertionEvidence: Equatable, Sendable {
  case inserted
  case refused
}

public enum MemoryReserveOutcome: Equatable, Sendable {
  case reserved(base: UInt64, placement: MemoryPlacementSource)
  case refused(SyscallErrorCode)
}

public enum MemoryReserveStep: Equatable, Sendable {
  /// Search the address space for a free gap before reserving anything. A
  /// zero hint cannot skip entropy evidence and fall back silently.
  case selectPlacement
  /// Insert the exact interval into fixed reservation storage after the gap
  /// was selected. Capacity or conflicting occupancy is a separate later
  /// refusal edge.
  case insertReservation
}

public struct MemoryReservePlan: Equatable, Sendable {
  public var outcome: MemoryReserveOutcome
  public var steps: [MemoryReserveStep]

  public init(outcome: MemoryReserveOutcome, steps: [MemoryReserveStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Memory.reserve` after fixed length, alignment and hint validation.
/// Placement is entirely before fixed reservation insertion: no reservation
/// slot is consumed while searching, and insertion failure cannot move an
/// already selected base.
public func assessMemoryReserveWire(
  hint: UInt64, placement: MemoryPlacementEvidence,
  insertion: MemoryReservationInsertionEvidence
) -> MemoryReservePlan {
  var steps: [MemoryReserveStep] = [.selectPlacement]
  func finish(_ outcome: MemoryReserveOutcome) -> MemoryReservePlan {
    MemoryReservePlan(outcome: outcome, steps: steps)
  }
  switch placement {
  case .fit(_, let source):
    guard (hint != 0) == (source == .hint) else { return finish(.refused(.internal)) }
  case .entropyUnavailable:
    guard hint == 0 else { return finish(.refused(.internal)) }
  case .noFit:
    break
  }

  let selected: (base: UInt64, source: MemoryPlacementSource)
  switch placement {
  case .entropyUnavailable, .noFit:
    return finish(.refused(.outOfMemory))
  case .fit(let base, let source):
    selected = (base, source)
  }
  steps.append(.insertReservation)
  guard insertion == .inserted else { return finish(.refused(.outOfMemory)) }
  return finish(.reserved(base: selected.base, placement: selected.source))
}

// MARK: - Memory.query

/// Mapping facts published in the fixed query record. The byte layout itself
/// is validated by the fixed wire oracle; these are the semantic fields whose
/// source and publication order are mutable evidence.
public struct MemoryQueryMappingEvidence: Equatable, Sendable {
  public var base: UInt64
  public var size: UInt64
  public var protection: MemoryProtectionWire
  public var options: UInt32
  public var objectKoid: UInt64
  public var objectOffset: UInt64
  public var committedBytes: UInt64

  public init(
    base: UInt64, size: UInt64, protection: MemoryProtectionWire,
    options: UInt32, objectKoid: UInt64, objectOffset: UInt64, committedBytes: UInt64
  ) {
    self.base = base
    self.size = size
    self.protection = protection
    self.options = options
    self.objectKoid = objectKoid
    self.objectOffset = objectOffset
    self.committedBytes = committedBytes
  }
}

/// What the address space proves contains the queried address. Mapping
/// lookup precedes reservation lookup; both cannot legitimately cover one
/// address, so a reservation answer has no object fields.
public enum MemoryQuerySpaceEvidence: Equatable, Sendable {
  case mapping(MemoryQueryMappingEvidence)
  case reservation(base: UInt64, size: UInt64)
  case hole
}

public enum MemoryQueryCopyEvidence: Equatable, Sendable {
  case written
  case faulted
}

public enum MemoryQueryOutcome: Equatable, Sendable {
  case answered(MemoryQuerySpaceEvidence)
  case refused(SyscallErrorCode)
}

public enum MemoryQueryStep: Equatable, Sendable {
  /// Query mapping evidence before reservation evidence while constructing
  /// the complete 56-byte record in kernel storage.
  case queryAddressSpace
  /// Publish the complete fixed record to user memory in exactly one copy.
  case publishFixedRecord
}

public struct MemoryQueryPlan: Equatable, Sendable {
  public var outcome: MemoryQueryOutcome
  public var steps: [MemoryQueryStep]

  public init(outcome: MemoryQueryOutcome, steps: [MemoryQueryStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Memory.query` after fixed output-capacity and span validation.
/// A hole never touches user memory. A found mapping or reservation is fully
/// constructed in kernel storage before the single copy-out, so a copy fault
/// cannot produce a partial record.
public func assessMemoryQueryWire(
  space: MemoryQuerySpaceEvidence, copy: MemoryQueryCopyEvidence
) -> MemoryQueryPlan {
  var steps: [MemoryQueryStep] = [.queryAddressSpace]
  func finish(_ outcome: MemoryQueryOutcome) -> MemoryQueryPlan {
    MemoryQueryPlan(outcome: outcome, steps: steps)
  }
  guard space != .hole else { return finish(.refused(.notFound)) }
  steps.append(.publishFixedRecord)
  guard copy == .written else { return finish(.refused(.invalidArgument)) }
  return finish(.answered(space))
}
