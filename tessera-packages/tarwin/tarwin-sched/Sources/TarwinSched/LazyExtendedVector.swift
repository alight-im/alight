/// Optional large vector units whose architectural state is too expensive to
/// save for every thread. Tarwin's base FP/vector frame is still eager; these
/// units are lazy exactly as section 12.10 requires: first use enables the
/// unit once, and only units ever used by the thread enter its switch mask.
public enum ExtendedVectorUnit: UInt8, Sendable {
  case sve = 0, sme = 1, amx = 2

  @_semantics("tarwin.context.any")
  public var bit: UInt8 { UInt8(1) << rawValue }
}

/// Per-thread lazy extended-unit state. The architecture owns the hardware
/// trap, register storage and XFD/CPACR/SMCR mechanics; this value is the
/// portable policy truth it must preserve across migration and context switch.
public struct LazyExtendedVectorState: Equatable, Sendable {
  public private(set) var usedMask: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Restore a mask already validated by the scheduler migration boundary.
  /// Not public: users of the policy object observe first-use traps rather
  /// than inventing use history.
  @_semantics("tarwin.context.any")
  init(validatedMask: UInt8) {
    usedMask = validatedMask
  }

  /// Record a first-use trap for `unit`. Returns true exactly once per thread
  /// and unit: that is the trap on which the architecture must enable the
  /// unit. Later uses do not trap, but the unit remains in the save mask for
  /// the rest of the thread's lifetime.
  @_semantics("tarwin.context.any")
  public mutating func noteFirstUse(_ unit: ExtendedVectorUnit) -> Bool {
    let bit = unit.bit
    if usedMask & bit != 0 { return false }
    usedMask |= bit
    return true
  }

  /// Units the architecture must save and restore for this thread. A thread
  /// that never used the unit keeps a zero bit and therefore pays nothing.
  @_semantics("tarwin.context.any")
  public var saveMask: UInt8 { usedMask }

  @_semantics("tarwin.context.any")
  public func uses(_ unit: ExtendedVectorUnit) -> Bool {
    usedMask & unit.bit != 0
  }
}
