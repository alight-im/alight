// Arm generic virtual timer state (CNTVCT/CNTVOFF, CNTV_CVAL, CNTV_TVAL and
// CNTV_CTL) made explicit in time. The hardware or host clock owner samples
// the physical counter and serializes calls on the vCPU/timer lane; this
// value type hides neither a clock nor a host timer object.

public struct ArmVirtualTimer: Sendable {
  /// The architectural virtual timer PPI presented to the vGIC.
  public static let interruptID: UInt32 = 27

  public private(set) var offset: UInt64 = 0
  public private(set) var compare: UInt64 = 0
  public private(set) var enabled = false
  public private(set) var masked = false
  public private(set) var asserted = false

  public init() {}

  /// CNTVCT is the physical counter minus CNTVOFF, modulo 2^64.
  public func virtualCount(at physical: UInt64) -> UInt64 {
    physical &- offset
  }

  /// Arm compares the complete unsigned virtual count with CVAL.
  public func conditionMet(at physical: UInt64) -> Bool {
    virtualCount(at: physical) >= compare
  }

  /// CNTV_CTL bits 0...2. ISTATUS is dynamic and reads as the counter
  /// condition regardless of ENABLE or IMASK; writes to it are ignored.
  public func readControl(at physical: UInt64) -> UInt64 {
    (enabled ? 1 : 0) | (masked ? 2 : 0) | (conditionMet(at: physical) ? 4 : 0)
  }

  /// CNTV_TVAL is the low 32 bits of CVAL minus the current virtual count.
  public func readTimerValue(at physical: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: compare &- virtualCount(at: physical))
  }

  public func readCompare() -> UInt64 { compare }
  public func readOffset() -> UInt64 { offset }

  private mutating func commit(
    _ input: ArmVirtualTimer, at physical: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = input
    let level = next.enabled && !next.masked && next.conditionMet(at: physical)
    if level != next.asserted {
      guard signal(level) else { return false }
      next.asserted = level
    }
    self = next
    return true
  }

  /// Advance the level output after time, an offset or control state changed.
  /// If signal fails, no part of the transition is committed and the caller
  /// retries the same observation rather than risking a duplicated or lost edge.
  @discardableResult
  public mutating func update(at physical: UInt64, signal: (Bool) -> Bool) -> Bool {
    commit(self, at: physical, signal: signal)
  }

  /// ENABLE and IMASK are writable; ISTATUS and all RES0 bits are ignored.
  @discardableResult
  public mutating func writeControl(
    _ value: UInt64, at physical: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.enabled = value & 1 != 0
    next.masked = value & 2 != 0
    return commit(next, at: physical, signal: signal)
  }

  @discardableResult
  public mutating func writeCompare(
    _ value: UInt64, at physical: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.compare = value
    return commit(next, at: physical, signal: signal)
  }

  /// Writing CNTV_TVAL sign-extends its 32-bit value and adds it to the
  /// current virtual count, modulo 2^64.
  @discardableResult
  public mutating func writeTimerValue(
    _ value: UInt32, at physical: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    let signed = Int64(Int32(bitPattern: value))
    next.compare = virtualCount(at: physical) &+ UInt64(bitPattern: signed)
    return commit(next, at: physical, signal: signal)
  }

  /// Restore already validated timer state beneath a stopped-vCPU context
  /// transfer. The level output is deliberately made unknown rather than
  /// preserved: the interrupt controller is restored as its own register set,
  /// and the next serialized timer update republishes a level transition
  /// exactly once. No clock is sampled here because the control snapshot's
  /// dynamic ISTATUS bit is not independent state.
  public mutating func restore(offset: UInt64, compare: UInt64, control: UInt64) {
    self.offset = offset
    self.compare = compare
    enabled = control & 1 != 0
    masked = control & 2 != 0
    asserted = false
  }

  /// CNTVOFF is a full-width wrapping offset. The hypervisor owns migration
  /// reanchoring; this type does not clamp or fabricate monotonicity.
  @discardableResult
  public mutating func writeOffset(
    _ value: UInt64, at physical: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.offset = value
    return commit(next, at: physical, signal: signal)
  }
}
