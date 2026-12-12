// §28.3 on aarch64: the Performance Monitors Extension (PMUv3, Arm ARM
// D13). Event counters 0 to N-1 and the cycle counter, slot 31.

/// The system registers the unit is driven through. The event counter
/// registers are reached through the selector (`PMSELR_EL0` with
/// `PMXEVTYPER_EL0` and `PMXEVCNTR_EL0`), which is safe because every call
/// runs with interrupts masked.
public enum ArmPmuRegister: UInt8, Sendable {
  case debugFeatures = 0  // ID_AA64DFR0_EL1
  case control = 1  // PMCR_EL0
  case enableSet = 2  // PMCNTENSET_EL0
  case enableClear = 3  // PMCNTENCLR_EL0
  case overflowClear = 4  // PMOVSCLR_EL0
  case interruptSet = 5  // PMINTENSET_EL1
  case interruptClear = 6  // PMINTENCLR_EL1
  case select = 7  // PMSELR_EL0
  case selectedType = 8  // PMXEVTYPER_EL0
  case selectedCount = 9  // PMXEVCNTR_EL0
  case cycleCount = 10  // PMCCNTR_EL0
  case cycleFilter = 11  // PMCCFILTR_EL0
  case commonEvents0 = 12  // PMCEID0_EL0
  case commonEvents1 = 13  // PMCEID1_EL0
  case userEnable = 14  // PMUSERENR_EL0
  // The Statistical Profiling Extension (Arm ARM D14).
  case profilingControl = 15  // PMSCR_EL1
  case profilingCount = 16  // PMSICR_EL1
  case profilingInterval = 17  // PMSIRR_EL1
  case profilingFilter = 18  // PMSFCR_EL1
  case profilingFeatures = 19  // PMSIDR_EL1
  case bufferLimit = 20  // PMBLIMITR_EL1
  case bufferPointer = 21  // PMBPTR_EL1
  case bufferStatus = 22  // PMBSR_EL1
  case bufferFeatures = 23  // PMBIDR_EL1
}

public protocol ArmPmuRegisters {
  func read(_ register: ArmPmuRegister) -> UInt64
  func write(_ register: ArmPmuRegister, _ value: UInt64)
  /// Make the profiling extension finish writing what it sampled before
  /// profiling was disabled (`PSB CSYNC`, then a data synchronization
  /// barrier), so that the buffer and its pointer can be read.
  func synchronizeProfiling()
}

public struct ArmPmu<Registers: ArmPmuRegisters>: CounterHardware {
  let registers: Registers
  /// Event counters (PMCR_EL0.N).
  public let eventCounters: UInt8
  /// Whether event counters are 64 bits (PMUv3p5, PMCR_EL0.LP).
  public let longEventCounters: Bool
  /// The kernel runs at EL2 (the host regime of §5.1) rather than EL1.
  let kernelAtEL2: Bool
  public let overflowInterrupt: Bool
  /// PMU bits owned for the life of the machine composition by another
  /// CPU-local consumer, one bit per architectural counter bit: indexed
  /// event counters in bits 0 through 30 and the cycle counter in bit 31.
  /// The hard-lockup watchdog is such an owner. Discovery does not stop,
  /// reconfigure, interrupt-clear or overflow-clear a reserved counter; no
  /// claim offers one and overflow acknowledgment leaves its sticky bit for
  /// that owner.
  public let externallyReservedSlots: UInt64
  static var cycleSlot: UInt8 { 31 }
  /// The statistical profiling buffer and the session it samples for
  /// (`ArmProfiling.swift`).
  var profiling = ArmProfilingState()

  public var slots: UInt8 { 32 }

  /// Bring this CPU's unit to a known state: every profiling-owned counter
  /// stopped, no profiling interrupt enabled or overflow pending, no access
  /// from EL0, the unit enabled. An externally reserved counter is outside
  /// that ownership and is deliberately not stopped, reset, reconfigured or
  /// overflow-acknowledged. Nil when the CPU has no PMUv3 or the reservation
  /// names a counter the CPU does not implement. `overflowInterrupt` says
  /// whether the unit's interrupt is routed to `CpuCounters.overflow`.
  public init?(
    registers: Registers, kernelAtEL2: Bool, overflowInterrupt: Bool,
    externallyReservedSlots: UInt64 = 0
  ) {
    let version = (registers.read(.debugFeatures) >> 8) & 0xf
    // 0 is no unit, 0xf an implementation-defined one.
    guard version != 0, version != 0xf else { return nil }
    self.registers = registers
    self.kernelAtEL2 = kernelAtEL2
    self.overflowInterrupt = overflowInterrupt
    self.externallyReservedSlots = externallyReservedSlots
    longEventCounters = version >= 6
    // PMCR.N is read-only discovery evidence, so it is available before the
    // control write. Bit 31 is the separate cycle counter rather than an
    // indexed event counter.
    let discoveredCounters = UInt8((registers.read(.control) >> 11) & 0x1f)
    let eventMask: UInt64 = (1 << UInt64(discoveredCounters)) - 1
    let implementedMask = eventMask | 1 << UInt64(ArmPmu.cycleSlot)
    guard externallyReservedSlots & ~implementedMask == 0 else { return nil }
    let clearMask: UInt64 = 0xffff_ffff & ~externallyReservedSlots
    registers.write(.enableClear, clearMask)
    registers.write(.interruptClear, clearMask)
    registers.write(.overflowClear, clearMask)
    registers.write(.userEnable, 0)
    // E, LC for a 64-bit cycle counter overflow and LP for 64-bit event
    // counters where they exist. P and C are one-shot reset bits for every
    // event counter and the cycle counter respectively, so each is omitted
    // whenever its reset would touch an externally owned counter. Unreserved
    // indexed counters are then reset individually below: no profiling
    // session observes their value before `start` writes it, but the unit's
    // known-state invariant is preserved exactly.
    var control: UInt64 = 1 | 1 << 6 | (longEventCounters ? 1 << 7 : 0)
    if externallyReservedSlots & eventMask == 0 { control |= 1 << 1 }
    if externallyReservedSlots & (1 << UInt64(ArmPmu.cycleSlot)) == 0 { control |= 1 << 2 }
    registers.write(.control, control)
    eventCounters = discoveredCounters
    if externallyReservedSlots & eventMask != 0 {
      var slot: UInt8 = 0
      while slot < eventCounters {
        if externallyReservedSlots & (1 << UInt64(slot)) == 0 {
          registers.write(.select, UInt64(slot))
          registers.write(.selectedCount, 0)
        }
        slot += 1
      }
    }
  }

  public func width(_ slot: UInt8) -> UInt8 {
    slot == ArmPmu.cycleSlot || longEventCounters ? 64 : 32
  }

  func implemented(_ event: UInt64) -> Bool {
    if event < 32 { return registers.read(.commonEvents0) & (1 << event) != 0 }
    if event < 64 { return registers.read(.commonEvents1) & (1 << (event - 32)) != 0 }
    // Events from 0x4000 are in the upper halves of the same registers.
    if event >= 0x4000, event < 0x4020 {
      return registers.read(.commonEvents0) & (1 << (event - 0x4000 + 32)) != 0
    }
    if event >= 0x4020, event < 0x4040 {
      return registers.read(.commonEvents1) & (1 << (event - 0x4020 + 32)) != 0
    }
    // An implementation-defined event has no identification bit.
    return event <= 0xffff
  }

  /// The architectural event for a selection, nil when this CPU does not
  /// implement one.
  func eventNumber(_ selection: CounterSelection) -> UInt64? {
    switch selection.event {
    case .cycles: return 0x11  // CPU_CYCLES
    case .instructions: return implemented(0x08) ? 0x08 : nil  // INST_RETIRED
    case .branches:
      if implemented(0x21) { return 0x21 }  // BR_RETIRED
      return implemented(0x0c) ? 0x0c : nil  // PC_WRITE_RETIRED
    case .branchMisses:
      if implemented(0x22) { return 0x22 }  // BR_MIS_PRED_RETIRED
      return implemented(0x10) ? 0x10 : nil  // BR_MIS_PRED
    case .cacheReferences: return implemented(0x04) ? 0x04 : nil  // L1D_CACHE
    case .cacheMisses: return implemented(0x03) ? 0x03 : nil  // L1D_CACHE_REFILL
    case .raw: return selection.raw <= 0xffff && implemented(selection.raw) ? selection.raw : nil
    }
  }

  /// PMEVTYPER and PMCCFILTR filter bits: P (31) stops counting at EL1, U
  /// (30) at EL0, NSH (27) lets the counter run at EL2.
  func filter(_ selection: CounterSelection) -> UInt64 {
    var bits: UInt64 = 0
    if !selection.user { bits |= 1 << 30 }
    if kernelAtEL2 {
      // Nothing of ours runs at EL1 in the host regime; guests do, and a
      // guest is not the kernel.
      bits |= 1 << 31
      if selection.kernel { bits |= 1 << 27 }
    } else if !selection.kernel {
      bits |= 1 << 31
    }
    return bits
  }

  public mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    let excluded = busy | externallyReservedSlots
    guard let event = eventNumber(selection) else { return nil }
    let bits = filter(selection)
    if selection.event == .cycles && excluded & (1 << UInt64(ArmPmu.cycleSlot)) == 0 {
      registers.write(.cycleFilter, bits)
      return ArmPmu.cycleSlot
    }
    // A second cycles session takes an event counter, where the CPU has
    // the event.
    if selection.event == .cycles && !implemented(event) { return nil }
    var slot: UInt8 = 0
    while slot < eventCounters {
      if excluded & (1 << UInt64(slot)) == 0 {
        registers.write(.select, UInt64(slot))
        registers.write(.selectedType, bits | event)
        return slot
      }
      slot += 1
    }
    return nil
  }

  public mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    let bit: UInt64 = 1 << UInt64(slot)
    registers.write(.enableClear, bit)
    if slot == ArmPmu.cycleSlot {
      registers.write(.cycleCount, value)
    } else {
      registers.write(.select, UInt64(slot))
      registers.write(.selectedCount, value)
    }
    registers.write(.overflowClear, bit)
    if interrupt { registers.write(.interruptSet, bit) } else { registers.write(.interruptClear, bit) }
    registers.write(.enableSet, bit)
  }

  public mutating func stop(_ slot: UInt8) {
    registers.write(.enableClear, 1 << UInt64(slot))
  }

  public func read(_ slot: UInt8) -> UInt64 {
    if slot == ArmPmu.cycleSlot { return registers.read(.cycleCount) }
    registers.write(.select, UInt64(slot))
    let value = registers.read(.selectedCount)
    return longEventCounters ? value : value & 0xffff_ffff
  }

  public mutating func overflowed() -> UInt64 {
    let pending = registers.read(.overflowClear) & 0xffff_ffff & ~externallyReservedSlots
    if pending != 0 { registers.write(.overflowClear, pending) }
    return pending
  }

  public mutating func release(_ slot: UInt8) {
    let bit: UInt64 = 1 << UInt64(slot)
    registers.write(.enableClear, bit)
    registers.write(.interruptClear, bit)
    registers.write(.overflowClear, bit)
  }
}
