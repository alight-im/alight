// RISC-V VS-mode timer state: htimedelta plus vstimecmp, explicit in time.
// The caller invokes this only when the henvcfg.STCE admission path makes
// vstimecmp visible; interrupt enables remain in the AIA/IMSIC state. All
// calls are serialized on the vCPU/timer lane.

public struct RVVirtualTimer: Sendable {
  /// htimedelta bit pattern. Virtual time is host time plus this value,
  /// modulo 2^64.
  public private(set) var timeDelta: UInt64
  /// vstimecmp. Zero is the deterministic reset state used by the reference
  /// hypervisor composition; the interrupt-enable state is outside this type.
  public private(set) var compare: UInt64
  public private(set) var asserted = false

  public init(timeDelta: UInt64 = 0, compare: UInt64 = 0) {
    self.timeDelta = timeDelta
    self.compare = compare
  }

  public func virtualTime(at hostTime: UInt64) -> UInt64 {
    hostTime &+ timeDelta
  }

  /// Sstc compares time and vstimecmp as complete unsigned integers. Wrap at
  /// UInt64.max therefore naturally deasserts on the following zero tick.
  public func conditionMet(at hostTime: UInt64) -> Bool {
    virtualTime(at: hostTime) >= compare
  }

  private mutating func commit(
    _ input: RVVirtualTimer, at hostTime: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = input
    let level = next.conditionMet(at: hostTime)
    if level != next.asserted {
      guard signal(level) else { return false }
      next.asserted = level
    }
    self = next
    return true
  }

  /// Reevaluate the level after time passes. A failed interrupt-state write
  /// commits no part of the timer transition and is retried with the same
  /// host-time observation.
  @discardableResult
  public mutating func update(at hostTime: UInt64, signal: (Bool) -> Bool) -> Bool {
    commit(self, at: hostTime, signal: signal)
  }

  @discardableResult
  public mutating func writeCompare(
    _ value: UInt64, at hostTime: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.compare = value
    return commit(next, at: hostTime, signal: signal)
  }

  /// Restore already validated state beneath a stopped-vCPU context
  /// transfer. The asserted output is rederived by the next serialized
  /// update so restoration cannot duplicate or lose an edge against the
  /// independently restored interrupt-file state.
  public mutating func restore(timeDelta: UInt64, compare: UInt64) {
    self.timeDelta = timeDelta
    self.compare = compare
    asserted = false
  }

  @discardableResult
  public mutating func writeTimeDelta(
    _ value: UInt64, at hostTime: UInt64, signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.timeDelta = value
    return commit(next, at: hostTime, signal: signal)
  }
}
