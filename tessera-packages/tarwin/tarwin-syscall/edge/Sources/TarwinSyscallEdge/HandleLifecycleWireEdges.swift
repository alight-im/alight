import TarwinSyscallExact

/// Exact wire and ownership edges of the generic handle lifecycle calls of
/// LibTessera section 3.5. These plans cover the operand shapes, evidence
/// order and batch/atomicity boundaries a direct trap issuer can observe.
/// The handle table's name generation, object lifetime machinery, operation
/// cancellation backend and user-copy fault implementation remain production
/// evidence; they enter these models only as explicit evidence values.

public struct HandleObjectIdentity: Equatable, Sendable {
  public var koid: UInt64
  public var kind: UInt32

  public init(koid: UInt64, kind: UInt32) {
    self.koid = koid
    self.kind = kind
  }
}

/// What the table proved about one name presented to Handle.close. A zero,
/// stale, out-of-range, wrong-salt or userspace-permanent name is the same
/// InvalidHandle wire refusal; the distinction is table-internal evidence.
public enum HandleCloseTableEvidence: Equatable, Sendable {
  case notCloseable
  case closeable(identity: HandleObjectIdentity, lastHandle: Bool)
}

public enum HandleCloseWireStep: Equatable, Sendable {
  case removePublication
  case invalidateOperations
  case releaseObjectReference
  case publishLastHandleClosed
}

public struct HandleCloseWirePlan: Equatable, Sendable {
  public var outcome: SyscallErrorCode
  public var steps: [HandleCloseWireStep]
  public var identity: HandleObjectIdentity?

  public init(
    outcome: SyscallErrorCode,
    steps: [HandleCloseWireStep],
    identity: HandleObjectIdentity?
  ) {
    self.outcome = outcome
    self.steps = steps
    self.identity = identity
  }
}

/// Handle.close has no scalar malformed-input lattice: every bit pattern is
/// a handle name and the live-publication lattice decides the outcome. A
/// successful close removes exactly that publication, publishes operation
/// invalidation while the close still owns the object reference, releases
/// the reference only after invalidation, and reports the closeable-handle
/// one-to-zero transition after the close itself has succeeded.
public func assessHandleCloseWire(
  _ evidence: HandleCloseTableEvidence
) -> HandleCloseWirePlan {
  guard case .closeable(let identity, let lastHandle) = evidence else {
    return HandleCloseWirePlan(outcome: .invalidHandle, steps: [], identity: nil)
  }
  var steps: [HandleCloseWireStep] = [
    .removePublication, .invalidateOperations, .releaseObjectReference,
  ]
  if lastHandle { steps.append(.publishLastHandleClosed) }
  return HandleCloseWirePlan(outcome: .ok, steps: steps, identity: identity)
}

public enum HandleCloseManyWireOutcome: Equatable, Sendable {
  case success
  case refused(SyscallErrorCode)
}

public enum HandleCloseManyWireStep: Equatable, Sendable {
  case validateCount
  case validateInputSpan
  case copyChunk(UInt64)
  case closeEntry(UInt64)
}

public struct HandleCloseManyWirePlan: Equatable, Sendable {
  public var outcome: HandleCloseManyWireOutcome
  public var steps: [HandleCloseManyWireStep]
  public var invalidEntries: [UInt64]
  public var closedEntries: [UInt64]
  public var lastHandleIdentities: [HandleObjectIdentity]
  public var copyFaultChunk: UInt64?

  public init(
    outcome: HandleCloseManyWireOutcome,
    steps: [HandleCloseManyWireStep],
    invalidEntries: [UInt64],
    closedEntries: [UInt64],
    lastHandleIdentities: [HandleObjectIdentity],
    copyFaultChunk: UInt64?
  ) {
    self.outcome = outcome
    self.steps = steps
    self.invalidEntries = invalidEntries
    self.closedEntries = closedEntries
    self.lastHandleIdentities = lastHandleIdentities
    self.copyFaultChunk = copyFaultChunk
  }
}

/// Handle.closeMany's input is an eight-byte-aligned array of whole handle
/// words. Count zero is success and performs no user access, even at an
/// otherwise impossible address. A nonzero count is bounded by the UInt32
/// wire ceiling before the complete array span is validated; either refusal
/// is InvalidArgument before any close.
///
/// `wordEvidence` is the immutable evidence the kernel would see if every
/// chunk copied. A nil entry, or the absence of an entry needed by the
/// declared count, is the first user-copy fault. Copying is chunk exact: the
/// production provider copies at most eight words as one batch, so a fault
/// anywhere in a chunk means no entry of that chunk is interpreted. Entries
/// closed by earlier chunks remain closed. Within copied input, an invalid
/// entry never stops the batch; every later valid entry is still closed and
/// the final answer is InvalidHandle. Duplicated names therefore naturally
/// appear as success followed by stale evidence when the caller models the
/// first close's mutation.
public func assessHandleCloseManyWire(
  address: UInt64,
  count: UInt64,
  userRange: Range<UInt64>,
  wordEvidence: [HandleCloseTableEvidence?]
) -> HandleCloseManyWirePlan {
  var steps: [HandleCloseManyWireStep] = [.validateCount]
  guard count != 0 else {
    return HandleCloseManyWirePlan(
      outcome: .success, steps: steps, invalidEntries: [], closedEntries: [],
      lastHandleIdentities: [], copyFaultChunk: nil)
  }
  guard count <= UInt64(UInt32.max) else {
    return HandleCloseManyWirePlan(
      outcome: .refused(.invalidArgument), steps: steps, invalidEntries: [],
      closedEntries: [], lastHandleIdentities: [], copyFaultChunk: nil)
  }

  steps.append(.validateInputSpan)
  let byteCount = count * 8
  switch assessSyscallTailBlock(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    break
  case .zeroLengthNoAccess, .refused:
    return HandleCloseManyWirePlan(
      outcome: .refused(.invalidArgument), steps: steps, invalidEntries: [],
      closedEntries: [], lastHandleIdentities: [], copyFaultChunk: nil)
  }

  var invalidEntries: [UInt64] = []
  var closedEntries: [UInt64] = []
  var lastHandleIdentities: [HandleObjectIdentity] = []
  var copyFaultChunk: UInt64?
  var index: UInt64 = 0
  while index < count {
    let chunk = index / 8
    let end = min(index + 8, count)
    var chunkEvidence: [HandleCloseTableEvidence] = []
    chunkEvidence.reserveCapacity(Int(end - index))
    var copiedWholeChunk = true
    var probe = index
    while probe < end {
      let evidenceIndex = Int(probe)
      guard evidenceIndex < wordEvidence.count,
        let word = wordEvidence[evidenceIndex]
      else {
        copiedWholeChunk = false
        break
      }
      chunkEvidence.append(word)
      probe += 1
    }
    guard copiedWholeChunk else {
      copyFaultChunk = chunk
      break
    }

    steps.append(.copyChunk(chunk))
    var offset: UInt64 = 0
    for evidence in chunkEvidence {
      let entry = index + offset
      steps.append(.closeEntry(entry))
      if case .closeable(let identity, let lastHandle) = evidence {
        closedEntries.append(entry)
        if lastHandle { lastHandleIdentities.append(identity) }
      } else {
        invalidEntries.append(entry)
      }
      offset += 1
    }
    index = end
  }

  if copyFaultChunk != nil {
    return HandleCloseManyWirePlan(
      outcome: .refused(.invalidArgument), steps: steps,
      invalidEntries: invalidEntries, closedEntries: closedEntries,
      lastHandleIdentities: lastHandleIdentities, copyFaultChunk: copyFaultChunk)
  }
  return HandleCloseManyWirePlan(
    outcome: invalidEntries.isEmpty ? .success : .refused(.invalidHandle),
    steps: steps, invalidEntries: invalidEntries, closedEntries: closedEntries,
    lastHandleIdentities: lastHandleIdentities, copyFaultChunk: nil)
}

public struct HandleInfoEvidence: Equatable, Sendable {
  public var kind: UInt32
  public var rights: UInt64
  public var objectID: UInt64

  public init(kind: UInt32, rights: UInt64, objectID: UInt64) {
    self.kind = kind
    self.rights = rights
    self.objectID = objectID
  }
}

public enum HandleInfoResolutionEvidence: Equatable, Sendable {
  case missing
  case found(HandleInfoEvidence)
}

public enum HandleInfoWriteEvidence: Equatable, Sendable {
  case written
  case fault
}

public enum HandleInfoWireStep: Equatable, Sendable {
  case validateOutputSpan
  case resolveHandle
  case serializeRecord
  case writeRecord
}

public struct HandleInfoWirePlan: Equatable, Sendable {
  public var outcome: SyscallErrorCode
  public var steps: [HandleInfoWireStep]
  public var record: [UInt8]

  public init(outcome: SyscallErrorCode, steps: [HandleInfoWireStep], record: [UInt8]) {
    self.outcome = outcome
    self.steps = steps
    self.record = record
  }
}

private func appendLittleEndian32(_ bytes: inout [UInt8], _ value: UInt32) {
  bytes.append(UInt8(truncatingIfNeeded: value))
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  bytes.append(UInt8(truncatingIfNeeded: value >> 16))
  bytes.append(UInt8(truncatingIfNeeded: value >> 24))
}

private func appendLittleEndian64(_ bytes: inout [UInt8], _ value: UInt64) {
  for shift in stride(from: UInt64(0), through: 56, by: 8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> shift))
  }
}

/// The exact 32-byte HandleInfo record. Type is u32 at byte zero with its
/// adjacent four bytes reserved zero; rights and object id are little-endian
/// u64 values at bytes eight and sixteen; the final eight bytes are reserved
/// zero. There is no partial short record in the fixed system-call form.
public func handleInfoWireRecord(_ evidence: HandleInfoEvidence) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  appendLittleEndian32(&bytes, evidence.kind)
  appendLittleEndian32(&bytes, 0)
  appendLittleEndian64(&bytes, evidence.rights)
  appendLittleEndian64(&bytes, evidence.objectID)
  appendLittleEndian64(&bytes, 0)
  return bytes
}

/// Handle.info validates the complete fixed output span before resolving the
/// handle. The byte buffer is deliberately not eight-byte aligned. A live
/// handle then yields one exact 32-byte record whose lifetime is copied
/// metadata rather than a borrowed object reference. User-memory write
/// failure after successful resolution is InvalidArgument; handle absence is
/// InvalidHandle and performs no write.
public func assessHandleInfoWire(
  address: UInt64,
  userRange: Range<UInt64>,
  resolution: HandleInfoResolutionEvidence,
  write: HandleInfoWriteEvidence
) -> HandleInfoWirePlan {
  var steps: [HandleInfoWireStep] = [.validateOutputSpan]
  switch assessUserByteSpan(address: address, byteCount: 32, userRange: userRange) {
  case .valid:
    break
  case .zeroLengthNoAccess, .refused:
    return HandleInfoWirePlan(outcome: .invalidArgument, steps: steps, record: [])
  }

  steps.append(.resolveHandle)
  guard case .found(let evidence) = resolution else {
    return HandleInfoWirePlan(outcome: .invalidHandle, steps: steps, record: [])
  }
  steps.append(.serializeRecord)
  let record = handleInfoWireRecord(evidence)
  steps.append(.writeRecord)
  guard write == .written else {
    return HandleInfoWirePlan(outcome: .invalidArgument, steps: steps, record: [])
  }
  return HandleInfoWirePlan(outcome: .ok, steps: steps, record: record)
}

public struct HandleDerivationSourceFacts: Equatable, Sendable {
  public var rights: UInt64
  public var borrowed: Bool
  public var permanent: Bool

  public init(rights: UInt64, borrowed: Bool, permanent: Bool) {
    self.rights = rights
    self.borrowed = borrowed
    self.permanent = permanent
  }
}

public enum HandleDerivationSourceEvidence: Equatable, Sendable {
  case missing
  case present(HandleDerivationSourceFacts)
}

/// Fixed table capacity evidence visible at one derivation. `publishedName`
/// is implementation evidence because the table, not the wire caller, draws
/// the name. Object liveness and the object rights ceiling are likewise
/// guaranteed by the live source publication rather than independent user
/// input.
public struct HandleDerivationTableEvidence: Equatable, Sendable {
  public var unusedFreeSlotAvailable: Bool
  public var closeableHandleCountAvailable: Bool
  public var publishedName: UInt64

  public init(
    unusedFreeSlotAvailable: Bool,
    closeableHandleCountAvailable: Bool,
    publishedName: UInt64
  ) {
    self.unusedFreeSlotAvailable = unusedFreeSlotAvailable
    self.closeableHandleCountAvailable = closeableHandleCountAvailable
    self.publishedName = publishedName
  }
}

public enum HandleDerivationWireOutcome: Equatable, Sendable {
  case installed(name: UInt64, rights: UInt64)
  case refused(SyscallErrorCode)
}

public enum HandleDerivationWireStep: Equatable, Sendable {
  case validateRights
  case resolveSource
  case proveDerivationAuthority
  case proveInstallationStorage
  case mintDuplicate
  case removeOldPublication
  case publishReplacement
  case propagateReplacement
}

public struct HandleReplacementWireEvidence: Equatable, Sendable {
  public var oldName: UInt64
  public var replacementName: UInt64
  public var sourceRights: UInt64
  public var replacementRights: UInt64

  public var revokedRights: UInt64 {
    sourceRights & ~replacementRights & UInt64(0xffff_ffff)
  }

  public init(
    oldName: UInt64, replacementName: UInt64,
    sourceRights: UInt64, replacementRights: UInt64
  ) {
    self.oldName = oldName
    self.replacementName = replacementName
    self.sourceRights = sourceRights
    self.replacementRights = replacementRights
  }
}

public struct HandleDerivationWirePlan: Equatable, Sendable {
  public var outcome: HandleDerivationWireOutcome
  public var steps: [HandleDerivationWireStep]
  public var replacement: HandleReplacementWireEvidence?
  public var derivedIsBorrowed: Bool
  public var derivedIsPermanent: Bool

  public init(
    outcome: HandleDerivationWireOutcome,
    steps: [HandleDerivationWireStep],
    replacement: HandleReplacementWireEvidence?,
    derivedIsBorrowed: Bool,
    derivedIsPermanent: Bool
  ) {
    self.outcome = outcome
    self.steps = steps
    self.replacement = replacement
    self.derivedIsBorrowed = derivedIsBorrowed
    self.derivedIsPermanent = derivedIsPermanent
  }
}

private func handleGeneration(_ name: UInt64) -> UInt64 {
  (name >> 20) & 0xf_ffff_ffff
}

/// Handle.duplicate and Handle.replace share exact rights prevalidation,
/// source resolution and no-amplification authority. The all-ones sentinel
/// is a same-rights request only for duplication. Duplicate requires the
/// source's Duplicate bit; replace does not. Both operations preserve the
/// borrowed/permanent character of the source publication rather than letting
/// userspace turn a kernel-issued borrowed name into ownership.
///
/// A duplicate consumes one unused table slot and, only for a closeable
/// capability, one closeable-handle count. A replacement normally reuses its
/// own slot even in a full table because the old generation is removed and
/// reinserted in the free chain before publication. The single terminal-edge
/// exception is a source already at the terminal generation when the table
/// has no other unused slot: retiring that slot would leave no publication
/// storage, so the call is TooManyHandles before mutation. Successful
/// replacement is atomic rather than close-plus-create: the replacement is
/// published before revocation evidence is propagated, and closeable-handle
/// lifetime accounting is preserved exactly.
public func assessHandleDerivationWire(
  operation: HandleRightsOperation,
  name: UInt64,
  rights: UInt64,
  source: HandleDerivationSourceEvidence,
  table: HandleDerivationTableEvidence
) -> HandleDerivationWirePlan {
  var steps: [HandleDerivationWireStep] = [.validateRights]
  guard assessHandleRightsWire(rights, operation: operation) == .valid else {
    return HandleDerivationWirePlan(
      outcome: .refused(.invalidArgument), steps: steps, replacement: nil,
      derivedIsBorrowed: false, derivedIsPermanent: false)
  }

  steps.append(.resolveSource)
  guard case .present(let facts) = source else {
    return HandleDerivationWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, replacement: nil,
      derivedIsBorrowed: false, derivedIsPermanent: false)
  }
  if operation == .replace, facts.permanent {
    return HandleDerivationWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, replacement: nil,
      derivedIsBorrowed: facts.borrowed, derivedIsPermanent: facts.permanent)
  }

  steps.append(.proveDerivationAuthority)
  let duplicateRight: UInt64 = 1
  let reduced = rights == UInt64.max ? facts.rights : rights
  let authority: Bool
  if operation == .duplicate {
    authority = facts.rights & duplicateRight != 0 && (facts.rights & reduced) == reduced
  } else {
    authority = (facts.rights & reduced) == reduced
  }
  guard authority else {
    return HandleDerivationWirePlan(
      outcome: .refused(.accessDenied), steps: steps, replacement: nil,
      derivedIsBorrowed: facts.borrowed, derivedIsPermanent: facts.permanent)
  }

  steps.append(.proveInstallationStorage)
  if operation == .duplicate {
    guard table.unusedFreeSlotAvailable else {
      return HandleDerivationWirePlan(
        outcome: .refused(.tooManyHandles), steps: steps, replacement: nil,
        derivedIsBorrowed: facts.borrowed, derivedIsPermanent: facts.permanent)
    }
    if !facts.borrowed, !table.closeableHandleCountAvailable {
      return HandleDerivationWirePlan(
        outcome: .refused(.tooManyHandles), steps: steps, replacement: nil,
        derivedIsBorrowed: facts.borrowed, derivedIsPermanent: facts.permanent)
    }
    steps.append(.mintDuplicate)
    return HandleDerivationWirePlan(
      outcome: .installed(name: table.publishedName, rights: reduced), steps: steps,
      replacement: nil, derivedIsBorrowed: facts.borrowed,
      derivedIsPermanent: facts.permanent)
  }

  let terminalGeneration = handleGeneration(name) == 0xf_ffff_ffff
  guard table.unusedFreeSlotAvailable || !terminalGeneration else {
    return HandleDerivationWirePlan(
      outcome: .refused(.tooManyHandles), steps: steps, replacement: nil,
      derivedIsBorrowed: facts.borrowed, derivedIsPermanent: facts.permanent)
  }
  steps.append(.removeOldPublication)
  steps.append(.publishReplacement)
  steps.append(.propagateReplacement)
  let publication = HandleReplacementWireEvidence(
    oldName: name, replacementName: table.publishedName,
    sourceRights: facts.rights, replacementRights: reduced)
  return HandleDerivationWirePlan(
    outcome: .installed(name: table.publishedName, rights: reduced), steps: steps,
    replacement: publication, derivedIsBorrowed: facts.borrowed,
    derivedIsPermanent: facts.permanent)
}
