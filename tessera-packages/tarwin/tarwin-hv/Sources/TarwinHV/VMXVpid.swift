// Intel SDM vol. 3C: virtual-processor identifiers and INVVPID.
//
// A VPID is a tag on combined guest translations in one logical processor.
// It is not a proof of freshness. This allocator therefore mirrors the SVM
// ASID generation rule: a vCPU may keep only an identifier allocated by the
// same generation of the same per-CPU pool; migration always allocates a new
// one, and pool wrap is impossible until an all-context invalidation succeeds
// on that CPU.

public extension VMXProcessor {
  /// Invalidate processor translations tagged by VPIDs. `vpid` and
  /// `linearAddress` are the architectural descriptor fields for kinds that
  /// consume them; `.allContexts` ignores both. Implementations execute or
  /// correctly virtualize INVVPID and return false when the invalidation did
  /// not complete. The default is fail-closed so existing instruction test
  /// doubles cannot silently authorize identifier reuse.
  mutating func invalidateVPID(
    _ kind: VMXVpidInvalidationKind, vpid: UInt16, linearAddress: UInt64
  ) -> Bool { false }

  /// Invalidate translations constructed from an EPT paging structure. The
  /// production machine owner uses this for stage-two map/unmap maintenance;
  /// the default is fail-closed for the same reason as INVVPID.
  mutating func invalidateEPT(_ kind: VMXEPTInvalidationKind, eptPointer: UInt64) -> Bool {
    false
  }
}

/// Architecturally encoded INVVPID invalidation kinds.
public enum VMXVpidInvalidationKind: UInt64, Sendable {
  case individualAddress = 0
  case singleContext = 1
  case allContexts = 2
  case singleContextRetainingGlobals = 3
}

/// Architecturally encoded INVEPT invalidation kinds.
public enum VMXEPTInvalidationKind: UInt64, Sendable {
  case singleContext = 1
  case allContexts = 2
}

public extension VMXVpidPool {
  /// One local identifier lease.
  struct Assignment: Equatable, Sendable {
    /// Non-zero VMCS VPID in the inclusive range 1...65535.
    public let vpid: UInt16
    /// Pool generation that allocated the identifier.
    public let generation: UInt64
    /// Stable logical-CPU pool identity that allocated the identifier.
    public let owner: UInt64
    /// True only when this lease required the pool-wrap all-context flush.
    /// First use of a fresh identifier does not flush; the creation contract
    /// is that the logical CPU starts clean.
    public let flushedWrap: Bool
  }
}

/// Per-logical-CPU allocator for VMX virtual-processor identifiers.
///
/// The pool's creation contract is exact: either the logical CPU has never
/// used VPIDs, or the machine owner has just completed an all-context INVVPID
/// there. Creating a fresh object on a CPU with unknown tagged translations is
/// not safe because a low identifier can collide with those translations.
/// Keeping one pool alive for the CPU avoids that ambiguity. `owner` is the
/// machine owner's stable identity of that logical CPU (normally its kernel
/// CPU index). A numeric VPID is meaningful only together with this owner:
/// two pools can otherwise hand out the same number in the same generation,
/// and migration evidence would become a collision rather than a proof.
///
/// `limit` is the exclusive allocation bound: the default allocates 1...65535.
/// A smaller limit is useful in tests and for machines that deliberately cap
/// identifiers. VPIDs are allocated densely rather than randomly; correctness
/// comes from the generation/flush proof, not identifier unpredictability.
public struct VMXVpidPool: Equatable, Sendable {
  public private(set) var generation: UInt64 = 1
  private var next: UInt32 = 1
  public let limit: UInt32
  public let owner: UInt64

  public init?(limit: UInt32 = 65_536, owner: UInt64) {
    // VPID zero means VPID is disabled. The 16-bit field makes 65536 the
    // exclusive end of the architecturally useful range.
    guard limit >= 2 && limit <= 65_536 else { return nil }
    self.limit = limit
    self.owner = owner
  }

  /// Lease an identifier for a vCPU arriving on this logical CPU.
  ///
  /// `current`, `currentGeneration` and `currentOwner` are the assignment
  /// stored with the vCPU. Only a lease of this exact CPU pool in its current
  /// generation is reused without any invalidation. Any other lease is
  /// replaced. When allocation wraps, the
  /// callback must perform `.allContexts` INVVPID on this CPU; on failure no
  /// identifier is consumed, the generation is unchanged and the vCPU must
  /// not enter. UInt64 generation overflow is refused rather than wrapped
  /// because equality is the allocator's only freshness proof.
  public mutating func assign(
    current: UInt16, currentGeneration: UInt64, currentOwner: UInt64,
    invalidateAllContexts: () -> Bool
  ) -> Assignment? {
    if current != 0 && UInt32(current) < limit && currentGeneration == generation
      && currentOwner == owner
    {
      return Assignment(vpid: current, generation: generation, owner: owner, flushedWrap: false)
    }
    var flushed = false
    if next >= limit {
      guard generation != UInt64.max, invalidateAllContexts() else { return nil }
      generation += 1
      next = 1
      flushed = true
    }
    let value = next
    next += 1
    return Assignment(
      vpid: UInt16(value), generation: generation, owner: owner, flushedWrap: flushed)
  }
}
