// §28.3 on rv64: the SBI performance monitoring extension (SBI 2.0 chapter
// 11, extension 0x504D55) to configure, start and stop counters, the
// counter CSRs to read them, and Sscofpmf's `scountovf` for overflow.

/// What the supervisor needs of the machine for counters.
public protocol RvPmuAccess {
  /// One SBI call of the performance monitoring extension: the error and
  /// the value the firmware returns.
  func sbi(
    _ function: UInt64, _ a0: UInt64, _ a1: UInt64, _ a2: UInt64, _ a3: UInt64, _ a4: UInt64
  ) -> (Int64, UInt64)
  /// A counter CSR by number: `cycle` (0xC00), `instret` (0xC02) or
  /// `hpmcounter3` to `hpmcounter31` (0xC03 to 0xC1F).
  func readCounter(_ csr: UInt16) -> UInt64
  /// `scountovf` (0xDA0), and clearing the local counter-overflow interrupt
  /// pending bit (`sip` bit 13).
  func readOverflow() -> UInt64
  func clearOverflowPending()
}

enum RvPmuFunction {
  static let counters: UInt64 = 0
  static let information: UInt64 = 1
  static let configure: UInt64 = 2
  static let start: UInt64 = 3
  static let stop: UInt64 = 4
}

public struct RvPmu<Access: RvPmuAccess>: CounterHardware {
  let access: Access
  /// Counters the firmware has, hardware and firmware ones.
  public let counters: UInt8
  /// Sscofpmf: counters can interrupt on overflow.
  public let overflowInterrupt: Bool
  /// Firmware counter slots owned for the life of the machine composition
  /// by another hart-local consumer, one bit per slot. The hard-lockup
  /// watchdog is such an owner. Initialization does not stop or reset those
  /// counters, no claim offers them, and their sticky overflow flags are
  /// never reported as profiling samples.
  public let externallyReservedSlots: UInt64
  /// Per counter: the CSR it is read through (zero for a firmware counter
  /// or one out of range) and its width.
  var csr: InlineArray<64, UInt16> = InlineArray(repeating: 0)
  var bits: InlineArray<64, UInt8> = InlineArray(repeating: 0)
  var running: UInt64 = 0

  public var slots: UInt8 { counters }


  /// Ask the firmware for its counters. Nil when it has no performance
  /// monitoring extension, no hardware counter, or an external reservation
  /// that does not name a hardware counter slot. `overflowInterrupt` is
  /// whether the CPU has Sscofpmf and its interrupt reaches
  /// `CpuCounters.overflow`.
  public init?(access: Access, overflowInterrupt: Bool, externallyReservedSlots: UInt64 = 0) {
    self.access = access
    self.overflowInterrupt = overflowInterrupt
    self.externallyReservedSlots = externallyReservedSlots
    let (error, count) = access.sbi(RvPmuFunction.counters, 0, 0, 0, 0, 0)
    guard error == 0, count != 0 else { return nil }
    counters = UInt8(count > 64 ? 64 : count)
    var usable = false
    var index: UInt64 = 0
    while index < UInt64(counters) {
      let (failed, information) = access.sbi(RvPmuFunction.information, index, 0, 0, 0, 0)
      // Bit 63 marks a firmware counter; those count firmware events, not
      // the CPU's.
      if failed == 0, information >> 63 == 0 {
        let number = information & 0xfff
        if number == 0xc00 || (number >= 0xc02 && number <= 0xc1f) {
          csr[Int(index)] = UInt16(number)
          bits[Int(index)] = UInt8(((information >> 12) & 0x3f) + 1)
          usable = true
        }
      }
      index += 1
    }
    guard usable, externallyReservedSlots & ~hardwareMask == 0 else { return nil }
    // Whatever an earlier kernel left running and this composition may own:
    // stop and reset it. An externally owned counter is deliberately outside
    // the mask, so discovery cannot destroy its event, value or heartbeat.
    _ = access.sbi(RvPmuFunction.stop, 0, hardwareMask & ~externallyReservedSlots, 1, 0, 0)
  }

  var hardwareMask: UInt64 {
    var mask: UInt64 = 0
    var index = 0
    while index < Int(counters) {
      if csr[index] != 0 { mask |= 1 << UInt64(index) }
      index += 1
    }
    return mask
  }

  public func width(_ slot: UInt8) -> UInt8 { bits[Int(slot)] }

  public mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    // Event index: type in bits 16 to 19 (0 general hardware, 2 raw), code
    // below; a raw event's number travels as the event data.
    let event: UInt64
    var data: UInt64 = 0
    switch selection.event {
    case .cycles: event = 1
    case .instructions: event = 2
    case .cacheReferences: event = 3
    case .cacheMisses: event = 4
    case .branches: event = 5
    case .branchMisses: event = 6
    case .raw:
      guard selection.raw < 1 << 48 else { return nil }
      event = 2 << 16
      data = selection.raw
    }
    var available = hardwareMask & ~busy & ~externallyReservedSlots
    if selection.period != 0 {
      // `cycle` and `instret` have no overflow flag; only the programmable
      // counters can sample.
      var index = 0
      while index < Int(counters) {
        if csr[index] < 0xc03 { available &= ~(1 << UInt64(index)) }
        index += 1
      }
    }
    if available == 0 { return nil }
    // Clear the value (bit 1); inhibit counting in VU and VS (bits 3, 4),
    // in machine mode (bit 7), and in U (bit 5) or S (bit 6) as selected.
    var flags: UInt64 = 1 << 1 | 1 << 3 | 1 << 4 | 1 << 7
    if !selection.user { flags |= 1 << 5 }
    if !selection.kernel { flags |= 1 << 6 }
    let (error, index) = access.sbi(RvPmuFunction.configure, 0, available, flags, event, data)
    guard error == 0, index < UInt64(counters), available & (1 << index) != 0 else { return nil }
    return UInt8(index)
  }

  public mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    let bit: UInt64 = 1 << UInt64(slot)
    // A counter that overflowed is stopped first: starting it again is what
    // clears its overflow flag.
    if running & bit != 0 { _ = access.sbi(RvPmuFunction.stop, UInt64(slot), 1, 0, 0, 0) }
    // Bit 0: set the initial value.
    _ = access.sbi(RvPmuFunction.start, UInt64(slot), 1, 1, value, 0)
    running |= bit
  }

  public mutating func stop(_ slot: UInt8) {
    _ = access.sbi(RvPmuFunction.stop, UInt64(slot), 1, 0, 0, 0)
    running &= ~(1 << UInt64(slot))
  }

  public func read(_ slot: UInt8) -> UInt64 {
    let value = access.readCounter(csr[Int(slot)])
    let width = bits[Int(slot)]
    return width >= 64 ? value : value & ((1 << UInt64(width)) - 1)
  }

  public mutating func overflowed() -> UInt64 {
    guard overflowInterrupt else { return 0 }
    // Bit n of scountovf is hpmcounter n; find the slots read through them.
    // The single local-counter-overflow pending bit is shared by every
    // owner. Clear it only when no externally owned overflow is present:
    // otherwise this profiling drain would destroy the evidence the other
    // owner's claim requires before that owner has run. Profiling counters
    // present in the same snapshot are still reported and restarted; the
    // interrupt then correctly remains pending for the external owner.
    let flags = access.readOverflow()
    var result: UInt64 = 0
    var externalPending = false
    var index = 0
    while index < Int(counters) {
      let number = csr[index]
      if number >= 0xc03, flags & (1 << UInt64(number - 0xc00)) != 0 {
        if externallyReservedSlots & (1 << UInt64(index)) == 0 {
          result |= 1 << UInt64(index)
        } else {
          externalPending = true
        }
      }
      index += 1
    }
    if !externalPending { access.clearOverflowPending() }
    return result
  }

  public mutating func release(_ slot: UInt8) {
    // Stop with reset (bit 0): the firmware forgets the event.
    _ = access.sbi(RvPmuFunction.stop, UInt64(slot), 1, 1, 0, 0)
    running &= ~(1 << UInt64(slot))
  }
}
