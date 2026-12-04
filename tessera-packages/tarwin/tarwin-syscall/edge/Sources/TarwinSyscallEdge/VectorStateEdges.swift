/// Exact floating-point and vector-state edges of Tarwin sections 10.2 and
/// 11.3. The oracle deliberately treats an architecture's ordinary user
/// frame as opaque bytes: every implementation width, optional register and
/// control/status word is inside that frame, and a system call has no result
/// it may write there. Therefore exact preservation is bit-for-bit equality
/// of the whole frame, not a comparison of a few named registers.

public enum VectorFramePreservationIssue: Equatable, Sendable {
  case frameLengthChanged(before: Int, after: Int)
  case byteMutated(offset: Int, before: UInt8, after: UInt8)
}

/// Compare the complete ordinary floating-point/vector frame before and after
/// one syscall. The first mutation is evidence enough for a counterexample;
/// scanning stops there rather than building an unbounded report. Zero-length
/// input is valid equality evidence only for an architecture composition that
/// genuinely has no such state; the oracle does not invent that hardware fact.
// Invariant: the two buffers are immutable evidence snapshots supplied by the
// caller. Indexing is bounded by each buffer's own count after the length
// check.
public func vectorFramePreservationIssue(
  before: UnsafeRawBufferPointer, after: UnsafeRawBufferPointer
) -> VectorFramePreservationIssue? {
  guard before.count == after.count else {
    return .frameLengthChanged(before: before.count, after: after.count)
  }
  for offset in 0..<before.count {
    let old = unsafe before[offset]
    let new = unsafe after[offset]
    if old != new {
      return .byteMutated(offset: offset, before: old, after: new)
    }
  }
  return nil
}

/// The optional large vector/matrix units section 11.3 makes lazy. The mask
/// representation is kernel-private evidence; no user call may observe or
/// supply it. SVE and SME are the aarch64 units named by the architecture
/// contract, AMX the x64 unit whose first-use fault is XFD.
public enum ExtendedVectorUnit: UInt8, CaseIterable, Equatable, Sendable {
  case sve = 0
  case sme = 1
  case amx = 2

  public var bit: UInt8 { UInt8(1) << rawValue }

  public static var allMask: UInt8 {
    ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.sme.bit | ExtendedVectorUnit.amx.bit
  }
}

public enum ExtendedVectorUseEdge: Equatable, Sendable {
  /// This thread had never used the unit: the access traps once so the kernel
  /// can enable the unit and allocate/select its saved-state slot.
  case trapToEnable
  /// The thread already used the unit: the same access on a later instruction
  /// or CPU must execute without another first-use trap.
  case executeWithoutTrap
}

/// Per-thread lazy extended-vector state. A unit enters the mask only through
/// architectural first use and never leaves it for the life of the thread.
/// This is an implementation type, not merely a comparator: a thread object
/// can store it directly and the architecture port can use its mask as the
/// save/restore work set.
public struct ThreadExtendedVectorState: Equatable, Sendable {
  public private(set) var usedUnitMask: UInt8

  public init() {
    usedUnitMask = 0
  }

  /// Import a previously produced mask exactly. Bits outside the units
  /// Tarwin knows cannot be saved meaningfully and are malformed kernel
  /// state, never a request to save extra ordinary vector state.
  public init?(exactUsedUnitMask mask: UInt8) {
    guard Self.exactUsedUnitMask(mask) else { return nil }
    usedUnitMask = mask
  }

  public static func exactUsedUnitMask(_ mask: UInt8) -> Bool {
    mask & ~ExtendedVectorUnit.allMask == 0
  }

  /// Apply one architectural access classified as belonging to `unit`.
  /// Only the first access of a thread reports the enabling trap.
  public mutating func use(_ unit: ExtendedVectorUnit) -> ExtendedVectorUseEdge {
    let bit = unit.bit
    if usedUnitMask & bit != 0 { return .executeWithoutTrap }
    usedUnitMask |= bit
    return .trapToEnable
  }

  public func isSavedAtThreadSwitch(_ unit: ExtendedVectorUnit) -> Bool {
    usedUnitMask & unit.bit != 0
  }

  /// Migration is a bit-for-bit move of the same thread object. This method
  /// constructs the destination mask explicitly so a scheduler cannot turn
  /// migration into accidental first-use state loss or invention.
  public func maskForMigration() -> UInt8 { usedUnitMask }
}

/// The save plan at one thread switch. Ordinary floating-point/vector state
/// is unconditional because section 11.3 saves it eagerly at every switch;
/// the optional units are exactly the used mask. Saving less loses user
/// state; saving an unused optional unit is wasted work the lazy rule exists
/// to prevent.
public struct ThreadVectorSwitchPlan: Equatable, Sendable {
  public let savesOrdinaryState: Bool
  public let extendedUnitMask: UInt8

  public init(savesOrdinaryState: Bool, extendedUnitMask: UInt8) {
    self.savesOrdinaryState = savesOrdinaryState
    self.extendedUnitMask = extendedUnitMask
  }

  public init(threadState: ThreadExtendedVectorState) {
    savesOrdinaryState = true
    extendedUnitMask = threadState.usedUnitMask
  }

  public func saves(_ unit: ExtendedVectorUnit) -> Bool {
    extendedUnitMask & unit.bit != 0
  }
}

public enum VectorSwitchPlanIssue: Equatable, Sendable {
  case ordinaryStateOmitted
  case unknownExtendedBits(UInt8)
  case usedUnitOmitted(ExtendedVectorUnit)
  case unusedUnitSaved(ExtendedVectorUnit)
}

/// Independent exactness check for a switch plan produced by any scheduler.
/// The expected thread mask is authoritative kernel state; the produced plan
/// must neither drop a used unit nor include one the thread has never used.
public func vectorSwitchPlanIssue(
  expectedThreadState: ThreadExtendedVectorState, produced: ThreadVectorSwitchPlan
) -> VectorSwitchPlanIssue? {
  guard produced.savesOrdinaryState else { return .ordinaryStateOmitted }
  let unknown = produced.extendedUnitMask & ~ExtendedVectorUnit.allMask
  guard unknown == 0 else { return .unknownExtendedBits(unknown) }
  for unit in ExtendedVectorUnit.allCases {
    let expected = expectedThreadState.isSavedAtThreadSwitch(unit)
    let actual = produced.saves(unit)
    if expected && !actual { return .usedUnitOmitted(unit) }
    if !expected && actual { return .unusedUnitSaved(unit) }
  }
  return nil
}
