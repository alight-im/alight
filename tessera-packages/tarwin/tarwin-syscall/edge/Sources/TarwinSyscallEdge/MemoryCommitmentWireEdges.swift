import TarwinSyscallExact

/// Exact wire edges of the Memory backing-commitment calls of LibTessera
/// section 6: `Memory.commit`, `Memory.decommit`, `Memory.lock` and
/// `Memory.unlock`. These validators cover the facts carried entirely by
/// the trap words and the ordering edges the kernel performs independent
/// of any particular memory composition: page geometry, the whole-range
/// prevalidation boundary, translation revocation before backing release,
/// and the exact result vocabulary of the lock pair. Mapping existence,
/// object backing, write rights behind a mapping, the discardable option,
/// memory pressure and pager behavior remain memory-composition evidence.
///
/// LibTessera preflights range geometry for its own callers, but direct
/// trap issuers bypass it; the kernel's two-pass walk is conformance
/// evidence, not implementation happenstance, and this oracle records it
/// independently of the production memory provider.

/// The page-geometry wire shape of one commit or decommit range. The
/// geometry lattice is exactly the shared address-range lattice of the
/// address-space calls: nonzero whole pages on both endpoints with no
/// wrap. This assessment composes that lattice rather than restating it,
/// so the two descriptions cannot drift.
public enum MemoryCommitRangeWireAssessment: Equatable, Sendable {
  case valid(end: UInt64)
  case refused(MemoryAddressRangeWireIssue)
}

/// Validate the trap-word geometry of a `Memory.commit` or
/// `Memory.decommit` range in the production order: machine page shape,
/// nonzero length, base alignment, length alignment, wrap. Every failure
/// here is InvalidArgument and precedes any address-space examination: a
/// geometrically impossible range never costs a mapping lookup.
public func assessMemoryCommitRangeWire(
  base: UInt64, length: UInt64, machinePageSize: UInt64
) -> MemoryCommitRangeWireAssessment {
  switch assessMemoryAddressRangeWire(
    base: base, length: length, machinePageSize: machinePageSize)
  {
  case .valid(let end):
    return .valid(end: end)
  case .refused(let issue):
    return .refused(issue)
  }
}

/// What one step of the whole-range prevalidation walk learned about the
/// cover of the next stretch of the range. The oracle models coverage as
/// evidence handed in by the address-space composition; whether any real
/// mapping exists is never wire shape.
public enum MemoryCommitCoverEvidence: Equatable, Sendable {
  /// No mapping covers the next byte: the hole ends the walk as NotFound.
  case hole
  /// A mapping covers the stretch. `writeRight` is the write authority
  /// the caller's mapping publication carries; `forbidsCommit` is the
  /// backing object's no-commit creation shape; `objectAlive` records
  /// whether the object behind the mapping still resolves.
  case covered(writeRight: Bool, forbidsCommit: Bool, objectAlive: Bool, bytesToNextEdge: UInt64)
}

/// The kernel error a commit or decommit prevalidation walk settles on,
/// in the production order of discovery within each covered stretch:
/// object death, then the operation-specific refusal.
public enum MemoryCommitPrevalidationOutcome: Equatable, Sendable {
  /// Every byte of the range is covered and admissible; the backing walk
  /// may begin. Prevalidation reaching this outcome is the only path on
  /// which any backing mutation is lawful.
  case admissible
  /// A stretch of the range has no mapping: NotFound.
  case holeFound
  /// Decommit reached a stretch the caller may not write: AccessDenied.
  case writeRightAbsent
  /// Commit reached a stretch backed by a no-commit object: BadState.
  case commitForbidden
  /// The object behind a covered stretch no longer resolves: Internal.
  case objectLost
  /// The walk was given malformed evidence (a zero-width stretch), which
  /// no conforming address space may produce.
  case malformedEvidence

  /// The kernel subsystem error code this outcome carries when it ends
  /// the call, or zero for an admissible walk.
  public var errorCode: SyscallErrorCode? {
    switch self {
    case .admissible: return nil
    case .holeFound: return .notFound
    case .writeRightAbsent: return .accessDenied
    case .commitForbidden: return .badState
    case .objectLost: return .internal
    case .malformedEvidence: return .internal
    }
  }
}

/// Walk the caller-supplied cover evidence for one commit or decommit
/// exactly as production prevalidation does: left to right from the range
/// base, one stretch at a time, stopping at the first refusal. The walk
/// never skips bytes: a conforming composition's stretches tile the range
/// exactly, and the oracle requires the accumulated cover to reach the end
/// precisely, neither short nor past it. No backward mutation edge exists
/// in this walk at all, so a refusal anywhere in the range is proof that
/// no backing was changed — the whole-range prevalidation boundary the
/// wire contract relies on.
///
/// `commit` selects the operation vocabulary: a commit walk refuses
/// no-commit backing, a decommit walk refuses unwritable stretches and
/// dead objects in the same positions production does. Per stretch,
/// production examines object resolution before the operation refusal for
/// decommit (the object lookup precedes the write-permission question in
/// the backing walk) while commit examines the forbid bit before object
/// resolution; the oracle preserves both orders exactly as wired.
public func assessMemoryCommitPrevalidation(
  commit: Bool, rangeLength: UInt64, evidence: [MemoryCommitCoverEvidence]
) -> MemoryCommitPrevalidationOutcome {
  var covered: UInt64 = 0
  for step in evidence {
    switch step {
    case .hole:
      return .holeFound
    case .covered(let writeRight, let forbidsCommit, let objectAlive, let width):
      if width == 0 { return .malformedEvidence }
      if covered > rangeLength || width > rangeLength - covered {
        // A stretch reaching past the end of the range is evidence no
        // tiling composition produces; treat it as malformed rather than
        // admitting a cover beyond the validated extent.
        return .malformedEvidence
      }
      if commit {
        if forbidsCommit { return .commitForbidden }
        if !objectAlive { return .objectLost }
      } else {
        if !writeRight { return .writeRightAbsent }
        if !objectAlive { return .objectLost }
      }
      covered += width
    }
  }
  return covered == rangeLength ? .admissible : .holeFound
}

/// The backing-walk publication edges of a commit or decommit that passed
/// prevalidation. These are ordering facts, not memory state: they hold on
/// every composition that implements the calls.
public enum MemoryBackingWalkOutcome: Equatable, Sendable {
  /// Every backing operation succeeded; the call succeeds.
  case completed
  /// A commit backing operation failed partway: OutOfMemory. Earlier
  /// stretches stay committed — the contract is best-effort forward
  /// progress, not rollback.
  case commitBackingFailed
  /// A decommit backing operation failed partway: Unsupported. Earlier
  /// stretches stay decommitted for the same reason.
  case decommitBackingFailed
  /// Decommit was asked to publish backing release before its translation
  /// revocation completed. This outcome is impossible in a conforming
  /// composition: revocation is proved first, and its failure is
  /// OutOfMemory with no backing released at all.
  case revocationIncomplete

  public var errorCode: SyscallErrorCode? {
    switch self {
    case .completed: return nil
    case .commitBackingFailed: return .outOfMemory
    case .decommitBackingFailed: return .unsupported
    case .revocationIncomplete: return .outOfMemory
    }
  }
}

/// Assess one backing walk. For decommit, `revocationProved` must be true
/// before the walk is lawful at all: production revokes every published
/// caller translation of the whole range, completing the shootdown, before
/// the first backing page is released, and a failed revocation ends the
/// call as OutOfMemory with zero backing operations. Commit has no such
/// edge: nothing is withdrawn when backing is added. `backingFailures` is
/// the count of backing operations the composition reports as failed in
/// walk order; the oracle needs only whether any failure exists because
/// the walk stops at the first.
public func assessMemoryBackingWalk(
  commit: Bool, revocationProved: Bool, backingFailure: Bool
) -> MemoryBackingWalkOutcome {
  if !commit && !revocationProved { return .revocationIncomplete }
  if backingFailure { return commit ? .commitBackingFailed : .decommitBackingFailed }
  return .completed
}

/// The exact result vocabulary of `Memory.lock`. The surviving-contents
/// answer is a strict boolean in the first result word: 1 when every page
/// survived since the last unlock, 0 when the contents were discarded and
/// now read as zero. No other value may appear, and the detail word is
/// zero in both cases. Whether the object is discardable, pinned elsewhere
/// or under pressure is composition evidence; the boolean lattice is wire.
public enum MemoryLockResultWireAssessment: Equatable, Sendable {
  case survived
  case discarded
  case invalidVocabulary(firstWord: UInt64)
}

public func assessMemoryLockResultWire(firstWord: UInt64) -> MemoryLockResultWireAssessment {
  switch firstWord {
  case 0: return .discarded
  case 1: return .survived
  default: return .invalidVocabulary(firstWord: firstWord)
  }
}

/// The exact result vocabulary of `Memory.unlock`. A successful unlock
/// carries no answer words at all: the first result word is meaningful
/// only for lock, and a conforming unlock publication is status alone.
/// The refusal edges that name object shape (not discardable, or a
/// volatile marking the backing store cannot represent) are BadState and
/// Internal respectively; both precede any pressure interaction, so no
/// refusal of unlock can discard contents.
public enum MemoryUnlockOutcome: Equatable, Sendable {
  /// The object is volatile again; later pressure may discard it.
  case published
  /// The object was never created discardable: BadState, nothing changes.
  case notDiscardable
  /// The backing store could not represent the volatile marking:
  /// Internal, nothing changes.
  case markingFailed

  public var errorCode: SyscallErrorCode? {
    switch self {
    case .published: return nil
    case .notDiscardable: return .badState
    case .markingFailed: return .internal
    }
  }
}

/// Compose the lock pair's one invariant: survival answers are coherent
/// only across an unlock boundary. A lock that follows no unlock of the
/// same object since its creation or since the previous lock reports
/// survival trivially — no pressure edge existed on which contents could
/// have been discarded while pinned. This is the wire-level reading of the
/// pin/volatile lattice: `unlockedSincePin` is the composition's evidence
/// that a volatile interval exists at all.
public func assessMemoryLockSurvivalCoherence(
  unlockedSincePin: Bool, discardedDuringVolatileInterval: Bool
) -> MemoryLockResultWireAssessment {
  if !unlockedSincePin { return .survived }
  return discardedDuringVolatileInterval ? .discarded : .survived
}
