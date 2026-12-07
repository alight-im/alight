/// Architectural timer state and access controls for an aarch64 guest.
///
/// Tarwin's hypervisor contract (Tarwin §23.4) puts the architectural timers
/// in the kernel. The mechanism has two halves whose ownership must not be
/// confused: CNTVOFF_EL2 and the virtual timer register frame are exact
/// architectural state of the currently resident lower-level timer context,
/// while CNTHCTL_EL2 selects whether lower exception levels may use the
/// physical timer directly or trap it for hypervisor emulation. This file
/// owns those encodings and register operations. vCPU context switching,
/// virtual-interrupt injection, migration, pause/snapshot serialization and
/// the policy choice between direct and emulated physical timers remain
/// hypervisor composition proofs.
///
/// The comparison arithmetic is architectural modulo arithmetic over the
/// effective counter view. A virtual timer compares CNTV_CVAL_EL0 with
/// CNTVCT_EL0, which is the physical count minus CNTVOFF_EL2. Passing the
/// host physical count directly as the effective virtual counter is wrong
/// whenever the guest offset is nonzero.

/// Which lower-level architectural timer a piece of state describes. The
/// register frames share one encoding but have different ownership: the
/// virtual timer is the direct architectural guest timer, while the physical
/// timer is normally trapped and emulated so the host does not lose its own
/// physical time base.
public enum ArmGuestTimerKind: UInt8, Equatable, Sendable {
  case physical = 0
  case virtual = 1

  /// Architectural non-secure PPI identifier the timer presents to a GIC
  /// interrupt controller: 30 for the physical timer and 27 for the virtual
  /// timer. Binding those lines, including their level-triggered shape, is
  /// interrupt-controller composition rather than timer arithmetic.
  @_semantics("tarwin.context.any")
  public var architecturalPPI: UInt32 {
    switch self {
    case .physical: 30
    case .virtual: 27
    }
  }

  /// Resolve an architectural non-secure timer PPI. Other interrupt
  /// identities are not architectural timer lines and must not be bound as
  /// timer output by composition.
  @_semantics("tarwin.context.any")
  public init?(architecturalPPI: UInt32) {
    switch architecturalPPI {
    case 30: self = .physical
    case 27: self = .virtual
    default: return nil
    }
  }
}

/// CNTV_CTL_EL0/CNTP_CTL_EL0 state. ENABLE is bit zero, IMASK bit one and
/// ISTATUS bit two; every other bit is reserved. ISTATUS is architectural
/// output state derived from ENABLE and the comparison, never an input bit
/// that a write may set independently.
public struct ArmGuestTimerControl: Equatable, Sendable {
  public static let enable: UInt64 = 1
  public static let interruptMasked: UInt64 = 2
  public static let interruptStatus: UInt64 = 4
  public static let architecturalMask: UInt64 = 7

  /// Complete raw control value, including any hardware-published ISTATUS.
  public let rawValue: UInt64

  /// Decode exact machine state. Reserved bits are malformed state rather
  /// than bits to carry forward hopefully.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~Self.architecturalMask == 0 else { return nil }
    self.rawValue = rawValue
  }

  /// Construct the exact input half of a control write. ISTATUS is derived
  /// by the timer and is therefore deliberately absent from this input.
  @_semantics("tarwin.context.any")
  public init(enable: Bool, interruptMasked: Bool) {
    rawValue = (enable ? Self.enable : 0) | (interruptMasked ? Self.interruptMasked : 0)
  }

  @_semantics("tarwin.context.any")
  public var enabled: Bool { rawValue & Self.enable != 0 }
  @_semantics("tarwin.context.any")
  public var interruptIsMasked: Bool { rawValue & Self.interruptMasked != 0 }
  @_semantics("tarwin.context.any")
  public var interruptIsAsserted: Bool { rawValue & Self.interruptStatus != 0 }

  /// The bits a control write may contain. Dropping ISTATUS here is exact,
  /// not normalization of unknown state: the architecture defines that bit
  /// as read-only timer output.
  @_semantics("tarwin.context.any")
  public var writeValue: UInt64 { rawValue & (Self.enable | Self.interruptMasked) }
}

/// One timer's exact compare/control register pair. Every 64-bit compare
/// value is representable; malformed state can arise only in the control
/// register, so construction validates that control before publication.
public struct ArmGuestTimerRegisterState: Equatable, Sendable {
  public let control: ArmGuestTimerControl
  public let compareValue: UInt64

  @_semantics("tarwin.context.any")
  public init(control: ArmGuestTimerControl, compareValue: UInt64) {
    self.control = control
    self.compareValue = compareValue
  }

  /// Whether the timer condition is met for `effectiveCounter`. The counter
  /// argument must already be the counter view the architecture compares:
  /// the physical count for a physical timer and the physical count minus
  /// CNTVOFF_EL2 for a virtual timer. A disabled timer never asserts ISTATUS
  /// even when the comparison would be true.
  @_semantics("tarwin.context.any")
  public func conditionIsMet(effectiveCounter: UInt64) -> Bool {
    control.enabled && effectiveCounter >= compareValue
  }

  /// Whether the interrupt output of this timer is asserted for the same
  /// exact effective counter view. Assertion is the conjunction of the timer
  /// condition and an unmasked interrupt; masking never clears ISTATUS
  /// itself.
  @_semantics("tarwin.context.any")
  public func interruptOutputIsAsserted(effectiveCounter: UInt64) -> Bool {
    conditionIsMet(effectiveCounter: effectiveCounter) && !control.interruptIsMasked
  }

  /// Whether hardware's ISTATUS bit agrees with the exact input state and
  /// effective counter. A mismatch is machine evidence of stale or foreign
  /// state, never a reason to reinterpret the comparison.
  @_semantics("tarwin.context.any")
  public func observedStatusIsExact(effectiveCounter: UInt64) -> Bool {
    control.interruptIsAsserted == conditionIsMet(effectiveCounter: effectiveCounter)
  }
}

/// Compute the effective virtual-counter view compared by the virtual timer
/// and read through CNTVCT_EL0 in the guest timer context. CNTVOFF_EL2 is
/// subtracted with modulo-2^64 arithmetic; every offset bit pattern is
/// architecturally meaningful. In Tarwin's E2H+TGE host regime this offset
/// does not apply to direct host or ordinary user counter reads, so callers
/// must use this helper only for the lower-level guest timer context.
@_semantics("tarwin.context.any")
public func armGuestVirtualCounter(
  physicalCounter: UInt64,
  offset: ArmVirtualCounterOffset
) -> UInt64 {
  physicalCounter &- offset.rawValue
}

/// Compute the compare value produced by an architectural TVAL write. TVAL
/// is a signed 32-bit count relative to the effective counter view; the
/// addition itself is modulo 2^64. Bits above bit thirty-one are outside the
/// architectural value written through TVAL and do not participate in the
/// operation, matching the register's RES0 upper half rather than truncating
/// meaningful evidence.
@_semantics("tarwin.context.any")
public func armTimerCompareAfterTimerValueWrite(
  effectiveCounter: UInt64,
  timerValueRaw: UInt64
) -> UInt64 {
  let delta = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: timerValueRaw)))
  return effectiveCounter &+ UInt64(bitPattern: delta)
}

/// Compute the exact low 32 bits an architectural TVAL read reports for one
/// compare value and effective counter. The result is the modulo difference;
/// interpreting it as signed time remaining is policy of the caller.
@_semantics("tarwin.context.any")
public func armTimerValueRead(
  compareValue: UInt64,
  effectiveCounter: UInt64
) -> UInt32 {
  UInt32(truncatingIfNeeded: compareValue &- effectiveCounter)
}

/// Behavioral emulation of one architectural timer frame. The register reads
/// and writes are the architecture's behavior rather than a simplified
/// software timer: control writes consume only ENABLE/IMASK, ISTATUS is
/// derived on reads, TVAL is a signed 32-bit relative value, and interrupt
/// output is a level that changes only when enabled, unmasked comparison
/// evidence changes. The type has fixed storage and no clock of its own; the
/// caller passes the effective counter view serialized with the operation.
///
/// Mutations are atomic with their interrupt-line transition. If the line
/// must change and `signal` refuses the transition, neither the register
/// mutation nor the line state is committed. This is what lets a hypervisor
/// bind the timer to a vGIC line without losing or duplicating a level.
public struct ArmArchitectedTimerEmulation: Equatable, Sendable {
  public private(set) var compareValue: UInt64
  public private(set) var enabled: Bool
  public private(set) var interruptMasked: Bool
  /// Last level accepted by the interrupt-line consumer. This is not part of
  /// CNTx_CTL; it is the edge of the composed output transition.
  public private(set) var interruptLineAsserted: Bool

  @_semantics("tarwin.context.any")
  public init(
    compareValue: UInt64 = 0,
    enabled: Bool = false,
    interruptMasked: Bool = false,
    interruptLineAsserted: Bool = false
  ) {
    self.compareValue = compareValue
    self.enabled = enabled
    self.interruptMasked = interruptMasked
    self.interruptLineAsserted = interruptLineAsserted
  }

  @_semantics("tarwin.context.any")
  private func timerCondition(effectiveCounter: UInt64) -> Bool {
    enabled && effectiveCounter >= compareValue
  }

  @_semantics("tarwin.context.any")
  private func outputLevel(effectiveCounter: UInt64) -> Bool {
    timerCondition(effectiveCounter: effectiveCounter) && !interruptMasked
  }

  /// Restore stored architectural frame input state with no accepted
  /// interrupt-line transition. The first serialized update recomputes the
  /// output and binds it to the line consumer; treating a stale line level as
  /// timer state would duplicate or lose interrupt evidence.
  @_semantics("tarwin.context.any")
  public init(registerState: ArmGuestTimerRegisterState) {
    self.init(
      compareValue: registerState.compareValue,
      enabled: registerState.control.enabled,
      interruptMasked: registerState.control.interruptIsMasked,
      interruptLineAsserted: false)
  }

  /// Stored architectural frame for capture or migration. ISTATUS is absent
  /// because it is derived output rather than independent state; after
  /// restoration the timer recomputes it from compare, ENABLE and time.
  @_semantics("tarwin.context.any")
  public var registerState: ArmGuestTimerRegisterState {
    ArmGuestTimerRegisterState(
      control: ArmGuestTimerControl(enable: enabled, interruptMasked: interruptMasked),
      compareValue: compareValue)
  }

  /// Exact CNTx_CTL read value for the effective counter. ISTATUS follows
  /// the enabled comparison; IMASK never erases it.
  @_semantics("tarwin.context.any")
  public func readControl(effectiveCounter: UInt64) -> UInt64 {
    (enabled ? ArmGuestTimerControl.enable : 0)
      | (interruptMasked ? ArmGuestTimerControl.interruptMasked : 0)
      | (timerCondition(effectiveCounter: effectiveCounter) ? ArmGuestTimerControl.interruptStatus : 0)
  }

  @_semantics("tarwin.context.any")
  public func readCompare() -> UInt64 { compareValue }

  /// Exact CNTx_TVAL read value for the effective counter.
  @_semantics("tarwin.context.any")
  public func readTimerValue(effectiveCounter: UInt64) -> UInt32 {
    armTimerValueRead(compareValue: compareValue, effectiveCounter: effectiveCounter)
  }

  /// Commit `next` if its output transition is accepted. Only a changed
  /// output level invokes `signal`; accepting it makes the line state part of
  /// the same indivisible value transition as the register mutation.
  @_semantics("tarwin.context.any")
  private mutating func commit(
    _ input: ArmArchitectedTimerEmulation,
    effectiveCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    var next = input
    let level = next.outputLevel(effectiveCounter: effectiveCounter)
    if level != next.interruptLineAsserted {
      guard signal(level) else { return false }
      next.interruptLineAsserted = level
    }
    self = next
    return true
  }

  /// Re-evaluate the output after time changed. No architectural register
  /// mutation occurs, but the output level can cross in either direction.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func update(effectiveCounter: UInt64, signal: (Bool) -> Bool) -> Bool {
    commit(self, effectiveCounter: effectiveCounter, signal: signal)
  }

  /// Architectural CNTx_CTL write. Only ENABLE and IMASK are writable;
  /// ISTATUS and every other bit are ignored by the write.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeControl(
    _ value: UInt64,
    effectiveCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.enabled = (value & ArmGuestTimerControl.enable) != 0
    next.interruptMasked = (value & ArmGuestTimerControl.interruptMasked) != 0
    return commit(next, effectiveCounter: effectiveCounter, signal: signal)
  }

  /// Architectural CNTx_CVAL write.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeCompare(
    _ value: UInt64,
    effectiveCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.compareValue = value
    return commit(next, effectiveCounter: effectiveCounter, signal: signal)
  }

  /// Architectural CNTx_TVAL write: signed low thirty-two bits relative to
  /// the effective counter, modulo 2^64.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeTimerValue(
    _ value: UInt64,
    effectiveCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    var next = self
    next.compareValue = armTimerCompareAfterTimerValueWrite(
      effectiveCounter: effectiveCounter, timerValueRaw: value)
    return commit(next, effectiveCounter: effectiveCounter, signal: signal)
  }
}

/// Behavioral virtual timer composed with its exact CNTVOFF_EL2 evidence.
/// All timer operations use the virtual view (`physical - offset`) while the
/// caller continues to sample the host physical counter. An offset mutation
/// is atomic with the interrupt-line transition it can cause.
public struct ArmGuestVirtualTimerEmulation: Equatable, Sendable {
  public private(set) var timer: ArmArchitectedTimerEmulation
  public private(set) var counterOffset: ArmVirtualCounterOffset

  @_semantics("tarwin.context.any")
  public init(
    timer: ArmArchitectedTimerEmulation = ArmArchitectedTimerEmulation(),
    counterOffset: ArmVirtualCounterOffset = .zero
  ) {
    self.timer = timer
    self.counterOffset = counterOffset
  }

  @_semantics("tarwin.context.any")
  public func virtualCounter(physicalCounter: UInt64) -> UInt64 {
    armGuestVirtualCounter(physicalCounter: physicalCounter, offset: counterOffset)
  }

  @_semantics("tarwin.context.any")
  public func readControl(physicalCounter: UInt64) -> UInt64 {
    timer.readControl(effectiveCounter: virtualCounter(physicalCounter: physicalCounter))
  }

  @_semantics("tarwin.context.any")
  public func readTimerValue(physicalCounter: UInt64) -> UInt32 {
    timer.readTimerValue(effectiveCounter: virtualCounter(physicalCounter: physicalCounter))
  }

  @_semantics("tarwin.context.any")
  public func readCompare() -> UInt64 { timer.readCompare() }
  @_semantics("tarwin.context.any")
  public func readOffset() -> ArmVirtualCounterOffset { counterOffset }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func update(physicalCounter: UInt64, signal: (Bool) -> Bool) -> Bool {
    timer.update(
      effectiveCounter: virtualCounter(physicalCounter: physicalCounter), signal: signal)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeControl(
    _ value: UInt64,
    physicalCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    timer.writeControl(
      value,
      effectiveCounter: virtualCounter(physicalCounter: physicalCounter),
      signal: signal)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeCompare(
    _ value: UInt64,
    physicalCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    timer.writeCompare(
      value,
      effectiveCounter: virtualCounter(physicalCounter: physicalCounter),
      signal: signal)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeTimerValue(
    _ value: UInt64,
    physicalCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    timer.writeTimerValue(
      value,
      effectiveCounter: virtualCounter(physicalCounter: physicalCounter),
      signal: signal)
  }

  /// Architectural CNTVOFF mutation for the owning vCPU context. The new
  /// counter view is used for the output transition; a refused line
  /// transition leaves both offset and timer state unchanged.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeOffset(
    _ value: ArmVirtualCounterOffset,
    physicalCounter: UInt64,
    signal: (Bool) -> Bool
  ) -> Bool {
    let newCounter = armGuestVirtualCounter(physicalCounter: physicalCounter, offset: value)
    guard timer.update(effectiveCounter: newCounter, signal: signal) else { return false }
    counterOffset = value
    return true
  }
}

/// Result of emulating one trapped architectural timer access. Counter and
/// frequency register writes are architecturally undefined in a virtualized
/// guest rather than ignored; refused line transitions are distinct so the
/// hypervisor can retry composition instead of treating the write as either
/// complete or a guest fault.
public enum ArmGuestTimerEmulatedAccessResult: Equatable, Sendable {
  case read(UInt64)
  case writeCompleted
  case lineTransitionRefused
  case undefinedWrite
}

/// Complete behavioral physical and virtual timer pair for one guest. The
/// pair owns fixed register storage, while physical time, timer frequency and
/// interrupt-line consumers remain external serialized inputs. This type
/// turns decoded MRS/MSR timer traps into exact architectural register reads
/// and writes without duplicating switch logic in each hypervisor backend.
public struct ArmGuestArchitectedTimerEmulation: Equatable, Sendable {
  public private(set) var physicalTimer: ArmArchitectedTimerEmulation
  public private(set) var virtualTimer: ArmGuestVirtualTimerEmulation

  @_semantics("tarwin.context.any")
  public init(
    physicalTimer: ArmArchitectedTimerEmulation = ArmArchitectedTimerEmulation(),
    virtualTimer: ArmGuestVirtualTimerEmulation = ArmGuestVirtualTimerEmulation()
  ) {
    self.physicalTimer = physicalTimer
    self.virtualTimer = virtualTimer
  }

  @_semantics("tarwin.context.any")
  public func virtualCounter(physicalCounter: UInt64) -> UInt64 {
    virtualTimer.virtualCounter(physicalCounter: physicalCounter)
  }

  /// Publish a new virtual counter offset through the pair. The mutation is
  /// atomic with the virtual timer output transition it can cause.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeVirtualCounterOffset(
    _ value: ArmVirtualCounterOffset,
    physicalCounter: UInt64,
    signalVirtual: (Bool) -> Bool
  ) -> Bool {
    virtualTimer.writeOffset(value, physicalCounter: physicalCounter, signal: signalVirtual)
  }

  /// Restore a complete pair from stored architectural state. Counter and
  /// line consumers are still external and must be serialized before the
  /// first update or guest entry.
  @_semantics("tarwin.context.any")
  public init(architecturalState: ArmGuestArchitectedTimerState) {
    physicalTimer = ArmArchitectedTimerEmulation(registerState: architecturalState.physicalTimer)
    virtualTimer = ArmGuestVirtualTimerEmulation(
      timer: ArmArchitectedTimerEmulation(registerState: architecturalState.virtualTimer),
      counterOffset: architecturalState.virtualCounterOffset)
  }

  /// Stored architectural state of the complete pair for capture or
  /// migration. Interrupt-line acceptance state is deliberately excluded: it
  /// belongs to the interrupt-controller composition and is re-established by
  /// the first serialized update after restoration rather than treated as
  /// timer register state.
  @_semantics("tarwin.context.any")
  public var architecturalState: ArmGuestArchitectedTimerState {
    ArmGuestArchitectedTimerState(
      physicalTimer: physicalTimer.registerState,
      virtualTimer: virtualTimer.timer.registerState,
      virtualCounterOffset: virtualTimer.counterOffset)
  }

  /// Apply one decoded system-register access. `writeValue` is consumed only
  /// for MSR writes; reads ignore it. Register mutation and its interrupt
  /// output transition remain atomic through the corresponding signal
  /// closure. Reads never synthesize a timer transition: time advancement is
  /// supplied separately by `update` so a guest register read cannot rewrite
  /// interrupt evidence as a side effect.
  @_semantics("tarwin.context.any")
  public mutating func apply(
    _ access: ArmGuestTimerSystemAccess,
    writeValue: UInt64 = 0,
    physicalCounter: UInt64,
    frequency: UInt64,
    signalPhysical: (Bool) -> Bool,
    signalVirtual: (Bool) -> Bool
  ) -> ArmGuestTimerEmulatedAccessResult {
    let virtualCounter = self.virtualCounter(physicalCounter: physicalCounter)
    switch access.direction {
    case .read:
      switch access.register {
      case .frequency:
        return .read(frequency & 0xffff_ffff)
      case .physicalCounter:
        return .read(physicalCounter)
      case .virtualCounter:
        return .read(virtualCounter)
      case .physicalTimerValue:
        return .read(UInt64(physicalTimer.readTimerValue(effectiveCounter: physicalCounter)))
      case .physicalControl:
        return .read(physicalTimer.readControl(effectiveCounter: physicalCounter))
      case .physicalCompare:
        return .read(physicalTimer.readCompare())
      case .virtualTimerValue:
        return .read(UInt64(virtualTimer.readTimerValue(physicalCounter: physicalCounter)))
      case .virtualControl:
        return .read(virtualTimer.readControl(physicalCounter: physicalCounter))
      case .virtualCompare:
        return .read(virtualTimer.readCompare())
      }
    case .write:
      switch access.register {
      case .frequency, .physicalCounter, .virtualCounter:
        return .undefinedWrite
      case .physicalTimerValue:
        return physicalTimer.writeTimerValue(
          writeValue, effectiveCounter: physicalCounter, signal: signalPhysical)
          ? .writeCompleted : .lineTransitionRefused
      case .physicalControl:
        return physicalTimer.writeControl(
          writeValue, effectiveCounter: physicalCounter, signal: signalPhysical)
          ? .writeCompleted : .lineTransitionRefused
      case .physicalCompare:
        return physicalTimer.writeCompare(
          writeValue, effectiveCounter: physicalCounter, signal: signalPhysical)
          ? .writeCompleted : .lineTransitionRefused
      case .virtualTimerValue:
        return virtualTimer.writeTimerValue(
          writeValue, physicalCounter: physicalCounter, signal: signalVirtual)
          ? .writeCompleted : .lineTransitionRefused
      case .virtualControl:
        return virtualTimer.writeControl(
          writeValue, physicalCounter: physicalCounter, signal: signalVirtual)
          ? .writeCompleted : .lineTransitionRefused
      case .virtualCompare:
        return virtualTimer.writeCompare(
          writeValue, physicalCounter: physicalCounter, signal: signalVirtual)
          ? .writeCompleted : .lineTransitionRefused
      }
    }
  }

  /// Advance both timer output evaluations at one serialized physical-count
  /// sample. Each line consumer is signalled only when that timer's output
  /// level changes. The operation is intentionally per-timer atomic rather
  /// than transactional across independent interrupt lines: the physical and
  /// virtual timer are separate architectural devices.
  @_semantics("tarwin.context.any")
  public mutating func update(
    physicalCounter: UInt64,
    signalPhysical: (Bool) -> Bool,
    signalVirtual: (Bool) -> Bool
  ) {
    _ = physicalTimer.update(effectiveCounter: physicalCounter, signal: signalPhysical)
    _ = virtualTimer.update(physicalCounter: physicalCounter, signal: signalVirtual)
  }
}

/// The architectural timer/counter system registers whose lower-level
/// accesses can be trapped for the in-kernel timer emulation. CNTFRQ is
/// included because the architecture exposes it through counter visibility
/// rather than as timer program state; it is not itself a counter value.
public enum ArmGuestTimerSystemRegister: UInt8, Equatable, Sendable {
  case frequency = 0
  case physicalCounter = 1
  case virtualCounter = 2
  case physicalTimerValue = 3
  case physicalControl = 4
  case physicalCompare = 5
  case virtualTimerValue = 6
  case virtualControl = 7
  case virtualCompare = 8

  /// Exact architectural system-register encoding. The encodings are the
  /// AArch64 EL0 timer frame used by both EL0 and EL1 guests.
  @_semantics("tarwin.context.any")
  public var encoding: ArmSystemRegisterEncoding {
    switch self {
    case .frequency:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 0, 0)
    case .physicalCounter:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 0, 1)
    case .virtualCounter:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 0, 2)
    case .physicalTimerValue:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 2, 0)
    case .physicalControl:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 2, 1)
    case .physicalCompare:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 2, 2)
    case .virtualTimerValue:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 3, 0)
    case .virtualControl:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 3, 1)
    case .virtualCompare:
      ArmSystemRegisterEncoding(architecturalOp0: 3, 3, 14, 3, 2)
    }
  }

  /// Resolve one system-register encoding exactly. Unknown encodings are
  /// not timer evidence and remain for the generic system-register exit.
  @_semantics("tarwin.context.any")
  public init?(encoding: ArmSystemRegisterEncoding) {
    switch encoding.key {
    case Self.frequency.encoding.key: self = .frequency
    case Self.physicalCounter.encoding.key: self = .physicalCounter
    case Self.virtualCounter.encoding.key: self = .virtualCounter
    case Self.physicalTimerValue.encoding.key: self = .physicalTimerValue
    case Self.physicalControl.encoding.key: self = .physicalControl
    case Self.physicalCompare.encoding.key: self = .physicalCompare
    case Self.virtualTimerValue.encoding.key: self = .virtualTimerValue
    case Self.virtualControl.encoding.key: self = .virtualControl
    case Self.virtualCompare.encoding.key: self = .virtualCompare
    default: return nil
    }
  }

  /// Timer frame whose register this is, or nil for frequency/counter reads.
  @_semantics("tarwin.context.any")
  public var timerKind: ArmGuestTimerKind? {
    switch self {
    case .physicalTimerValue, .physicalControl, .physicalCompare: .physical
    case .virtualTimerValue, .virtualControl, .virtualCompare: .virtual
    case .frequency, .physicalCounter, .virtualCounter: nil
    }
  }

  /// Whether the architectural register is read-only at a lower exception
  /// level. A trapped write to one of these is not a writable-timer emulation
  /// operation and must follow the hypervisor's invalid-access policy.
  @_semantics("tarwin.context.any")
  public var readOnlyAtLowerEL: Bool {
    switch self {
    case .frequency, .physicalCounter, .virtualCounter: true
    case .physicalTimerValue, .physicalControl, .physicalCompare,
      .virtualTimerValue, .virtualControl, .virtualCompare:
      false
    }
  }
}

/// One trapped architectural timer/counter access, decoded exactly from the
/// MRS/MSR trap syndrome. The target general-purpose register is preserved
/// because emulation must read or write the guest frame without guessing
/// which register the instruction named.
public struct ArmGuestTimerSystemAccess: Equatable, Sendable {
  public let register: ArmGuestTimerSystemRegister
  public let targetRegister: UInt8
  public let direction: ArmSystemRegisterDirection

  @_semantics("tarwin.context.any")
  public init?(trap: ArmSystemRegisterTrap) {
    guard let register = ArmGuestTimerSystemRegister(encoding: trap.encoding) else { return nil }
    self.register = register
    targetRegister = trap.targetRegister
    direction = trap.direction
  }
}

/// Lower-level timer access policy encoded in CNTHCTL_EL2 when HCR_EL2.E2H
/// is set, as it is in Tarwin's fixed VHE host regime. Physical counter and
/// timer permissions are positive architectural enables at bits ten and
/// eleven; virtual timer and counter trapping are positive trap controls at
/// bits thirteen and fourteen. Mixing those directions in one type is
/// deliberate because it makes the hardware polarity impossible to hide.
///
/// Tarwin's ordinary guest policy is direct virtual timer access and trapped
/// physical timer access. That gives the guest its architectural virtual
/// time base while preserving the host physical timer as host machine state.
/// Alternative policies are representable because nested composition or
/// paravirtualization evidence can require them.
public struct ArmGuestTimerAccessPolicy: Equatable, Sendable {
  /// EL1 physical-counter reads trap to EL2 when true. When false,
  /// CNTHCTL_EL2.EL1PCTEN permits the architectural physical counter view.
  public let physicalCounterTraps: Bool
  /// EL1 physical timer register accesses trap to EL2 when true. When false,
  /// CNTHCTL_EL2.EL1PTEN permits direct use of the physical timer frame.
  public let physicalTimerTraps: Bool
  /// EL1 virtual-counter reads trap to EL2 when true through
  /// CNTHCTL_EL2.EL1TVCT.
  public let virtualCounterTraps: Bool
  /// EL1 virtual timer register accesses trap to EL2 when true through
  /// CNTHCTL_EL2.EL1TVT.
  public let virtualTimerTraps: Bool

  @_semantics("tarwin.context.any")
  public init(
    physicalCounterTraps: Bool,
    physicalTimerTraps: Bool,
    virtualCounterTraps: Bool,
    virtualTimerTraps: Bool
  ) {
    self.physicalCounterTraps = physicalCounterTraps
    self.physicalTimerTraps = physicalTimerTraps
    self.virtualCounterTraps = virtualCounterTraps
    self.virtualTimerTraps = virtualTimerTraps
  }

  /// Direct virtual timer and counter access, with both physical counter and
  /// physical timer accesses trapped for kernel emulation.
  public static let directVirtualEmulatedPhysical = Self(
    physicalCounterTraps: true,
    physicalTimerTraps: true,
    virtualCounterTraps: false,
    virtualTimerTraps: false)

  /// Complete direct access to both architectural timer frames. This is an
  /// explicit policy, never a default: it gives lower exception levels the
  /// same physical time base the host itself uses.
  public static let directPhysicalAndVirtual = Self(
    physicalCounterTraps: false,
    physicalTimerTraps: false,
    virtualCounterTraps: false,
    virtualTimerTraps: false)

  /// Trap both timer frames and both counter reads, the maximum-emulation
  /// boundary used when the hypervisor must observe every architectural time
  /// access.
  public static let fullyEmulated = Self(
    physicalCounterTraps: true,
    physicalTimerTraps: true,
    virtualCounterTraps: true,
    virtualTimerTraps: true)

  /// Bits owned by this policy in the E2H form of CNTHCTL_EL2.
  public static let controlledBits: UInt64 = (1 << 10) | (1 << 11) | (1 << 13) | (1 << 14)

  /// Exact encoded value of the owned field, with all unowned bits zero.
  @_semantics("tarwin.context.any")
  public var encodedBits: UInt64 {
    (physicalCounterTraps ? UInt64(0) : UInt64(1) << 10)
      | (physicalTimerTraps ? UInt64(0) : UInt64(1) << 11)
      | (virtualTimerTraps ? UInt64(1) << 13 : UInt64(0))
      | (virtualCounterTraps ? UInt64(1) << 14 : UInt64(0))
  }

  /// Decode exactly the owned field. Every bit combination is architecturally
  /// meaningful, so there is no nil case; unowned CNTHCTL bits are not input.
  @_semantics("tarwin.context.any")
  public init(encodedBits: UInt64) {
    let field = encodedBits & Self.controlledBits
    physicalCounterTraps = (field & (1 << 10)) == 0
    physicalTimerTraps = (field & (1 << 11)) == 0
    virtualTimerTraps = (field & (1 << 13)) != 0
    virtualCounterTraps = (field & (1 << 14)) != 0
  }
}

/// Lower exception level whose architectural timer access is being decided.
/// EL0 has the guest's own CNTKCTL visibility boundary before the EL2 trap
/// boundary; EL1 does not consult CNTKCTL.
public enum ArmGuestTimerAccessExceptionLevel: UInt8, Equatable, Sendable {
  case el0 = 0
  case el1 = 1
}

/// Exact access outcome before timer emulation runs. A trap is architectural
/// routing evidence, while an undefined write is behavior of the register
/// itself after visibility and hypervisor permission have been accepted.
public enum ArmGuestTimerAccessDecision: Equatable, Sendable {
  case allow
  case trapToEL1
  case trapToEL2
  case undefined
}

/// Decide one lower-level timer/counter access in the non-TGE virtual-machine
/// regime using the guest's exact CNTKCTL_EL1 state and the E2H form of
/// CNTHCTL_EL2 policy. Tarwin host user access in the fixed E2H+TGE regime is
/// the separate `ArmUserCounterAccess` surface, not this guest decision. The
/// ordering is
/// architectural: at EL0 a missing CNTKCTL grant traps to EL1 before EL2
/// policy is considered; otherwise the positive physical permissions or
/// positive virtual trap controls route to EL2. A write to a read-only
/// counter or frequency register is undefined only after those access
/// boundaries accept it. Frequency has no independent EL2 trap bit here.
@_semantics("tarwin.context.any")
public func armGuestTimerAccessDecision(
  register: ArmGuestTimerSystemRegister,
  direction: ArmSystemRegisterDirection,
  exceptionLevel: ArmGuestTimerAccessExceptionLevel,
  counterControl: ArmGuestCounterControlState,
  hypervisorPolicy: ArmGuestTimerAccessPolicy
) -> ArmGuestTimerAccessDecision {
  if exceptionLevel == .el0 {
    let visibleAtEL0: Bool
    switch register {
    case .frequency:
      visibleAtEL0 = counterControl.frequencyIsVisible
    case .physicalCounter:
      visibleAtEL0 = counterControl.physicalCounterIsVisible
    case .virtualCounter:
      visibleAtEL0 = counterControl.virtualCounterIsVisible
    case .physicalTimerValue, .physicalControl, .physicalCompare:
      visibleAtEL0 = counterControl.physicalTimerIsVisible
    case .virtualTimerValue, .virtualControl, .virtualCompare:
      visibleAtEL0 = counterControl.virtualTimerIsVisible
    }
    guard visibleAtEL0 else { return .trapToEL1 }
  }

  switch register {
  case .frequency:
    break
  case .physicalCounter:
    if hypervisorPolicy.physicalCounterTraps { return .trapToEL2 }
  case .virtualCounter:
    if hypervisorPolicy.virtualCounterTraps { return .trapToEL2 }
  case .physicalTimerValue, .physicalControl, .physicalCompare:
    if hypervisorPolicy.physicalTimerTraps { return .trapToEL2 }
  case .virtualTimerValue, .virtualControl, .virtualCompare:
    if hypervisorPolicy.virtualTimerTraps { return .trapToEL2 }
  }

  if direction == .write && register.readOnlyAtLowerEL { return .undefined }
  return .allow
}

/// Compose a complete CNTHCTL_EL2 write by replacing only the guest timer
/// access policy owned here. User EL0 grants, event-stream control, enhanced
/// counter virtualization and every other feature field are preserved exactly
/// because they are separate architectural ownership boundaries.
@_semantics("tarwin.context.any")
public func armGuestTimerAccessControlWriteValue(
  current: UInt64,
  policy: ArmGuestTimerAccessPolicy
) -> UInt64 {
  (current & ~ArmGuestTimerAccessPolicy.controlledBits) | policy.encodedBits
}

/// Decode the currently published guest timer policy from a complete
/// CNTHCTL_EL2 value, ignoring fields owned by other timer and counter
/// surfaces exactly as publication preserves them.
@_semantics("tarwin.context.any")
public func armGuestTimerAccessPolicy(cnthctl: UInt64) -> ArmGuestTimerAccessPolicy {
  ArmGuestTimerAccessPolicy(encodedBits: cnthctl & ArmGuestTimerAccessPolicy.controlledBits)
}

/// Exact register state of both lower-level architectural timer frames plus
/// the virtual counter offset. This is a state snapshot description only:
/// atomic capture of several independent registers is impossible, so the
/// hypervisor must serialize the vCPU and normally disable timer delivery
/// before treating the fields as one migration or snapshot generation.
public struct ArmGuestArchitectedTimerState: Equatable, Sendable {
  public let physicalTimer: ArmGuestTimerRegisterState
  public let virtualTimer: ArmGuestTimerRegisterState
  public let virtualCounterOffset: ArmVirtualCounterOffset

  @_semantics("tarwin.context.any")
  public init(
    physicalTimer: ArmGuestTimerRegisterState,
    virtualTimer: ArmGuestTimerRegisterState,
    virtualCounterOffset: ArmVirtualCounterOffset
  ) {
    self.physicalTimer = physicalTimer
    self.virtualTimer = virtualTimer
    self.virtualCounterOffset = virtualCounterOffset
  }

  /// Effective virtual counter for one host physical-counter sample under
  /// this state's offset.
  @_semantics("tarwin.context.any")
  public func virtualCounter(physicalCounter: UInt64) -> UInt64 {
    armGuestVirtualCounter(physicalCounter: physicalCounter, offset: virtualCounterOffset)
  }

  /// Whether either architectural timer interrupt output is asserted for
  /// one host physical-counter sample. The physical timer compares directly
  /// with that count and the virtual timer compares with the offset view.
  /// This is architectural output evidence only; delivering it as the right
  /// virtual interrupt is the in-kernel interrupt-controller composition.
  @_semantics("tarwin.context.any")
  public func interruptOutputIsAsserted(physicalCounter: UInt64) -> Bool {
    physicalTimer.interruptOutputIsAsserted(effectiveCounter: physicalCounter)
      || virtualTimer.interruptOutputIsAsserted(
        effectiveCounter: virtualCounter(physicalCounter: physicalCounter))
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_read_cnthctl")
  @_semantics("tarwin.context.any")
  private func readCNTHCTL() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cnthctl")
  @_semantics("tarwin.context.any")
  private func writeCNTHCTL(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_cntv_ctl")
  @_semantics("tarwin.context.any")
  private func readCNTVControl() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntv_ctl")
  @_semantics("tarwin.context.any")
  private func writeCNTVControl(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_cntv_cval")
  @_semantics("tarwin.context.any")
  private func readCNTVCompare() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntv_cval")
  @_semantics("tarwin.context.any")
  private func writeCNTVCompare(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_cntv_tval")
  @_semantics("tarwin.context.any")
  private func readCNTVTimerValue() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntv_tval")
  @_semantics("tarwin.context.any")
  private func writeCNTVTimerValue(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_cntp_ctl")
  @_semantics("tarwin.context.any")
  private func readCNTPControl() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntp_ctl")
  @_semantics("tarwin.context.any")
  private func writeCNTPControl(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_cntp_cval")
  @_semantics("tarwin.context.any")
  private func readCNTPCompare() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntp_cval")
  @_semantics("tarwin.context.any")
  private func writeCNTPCompare(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_cntp_tval")
  @_semantics("tarwin.context.any")
  private func readCNTPTimerValue() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntp_tval")
  @_semantics("tarwin.context.any")
  private func writeCNTPTimerValue(_ value: UInt64)

  /// Capture the currently resident virtual timer frame exactly. The two
  /// registers cannot change as one atomic machine object, so the caller must
  /// serialize the vCPU and normally disable the timer before using the pair
  /// as migration evidence. nil means the control register carried reserved
  /// state and no architectural interpretation exists.
  @_semantics("tarwin.context.any")
  public func armCaptureGuestVirtualTimer() -> ArmGuestTimerRegisterState? {
    guard let control = ArmGuestTimerControl(rawValue: readCNTVControl()) else { return nil }
    return ArmGuestTimerRegisterState(control: control, compareValue: readCNTVCompare())
  }

  /// Capture the currently resident physical timer frame exactly under the
  /// same serialization contract as `armCaptureGuestVirtualTimer`.
  @_semantics("tarwin.context.any")
  public func armCaptureGuestPhysicalTimer() -> ArmGuestTimerRegisterState? {
    guard let control = ArmGuestTimerControl(rawValue: readCNTPControl()) else { return nil }
    return ArmGuestTimerRegisterState(control: control, compareValue: readCNTPCompare())
  }

  /// Publish the virtual timer compare value before its input control bits.
  /// Compare-first ordering prevents an enabled control write from arming a
  /// stale compare value; readback proves the exact compare register and the
  /// exact writable control bits. ISTATUS is deliberately excluded because
  /// the hardware derives it from the comparison and may legitimately set it
  /// immediately after an enabled write.
  @_semantics("tarwin.context.any")
  public func armPublishGuestVirtualTimer(_ state: ArmGuestTimerRegisterState) -> Bool {
    writeCNTVCompare(state.compareValue)
    writeCNTVControl(state.control.writeValue)
    return readCNTVCompare() == state.compareValue
      && (readCNTVControl() & (ArmGuestTimerControl.enable | ArmGuestTimerControl.interruptMasked)
        == state.control.writeValue)
  }

  /// Publish the physical timer frame with the same compare-first exactness
  /// contract as the virtual timer. Tarwin normally keeps lower-level access
  /// trapped and uses this state only for the kernel's emulated timer context.
  @_semantics("tarwin.context.any")
  public func armPublishGuestPhysicalTimer(_ state: ArmGuestTimerRegisterState) -> Bool {
    writeCNTPCompare(state.compareValue)
    writeCNTPControl(state.control.writeValue)
    return readCNTPCompare() == state.compareValue
      && (readCNTPControl() & (ArmGuestTimerControl.enable | ArmGuestTimerControl.interruptMasked)
        == state.control.writeValue)
  }

  /// Program the virtual timer through its architectural relative-value
  /// interface. The write is exact machine behavior, not an arithmetic model:
  /// hardware computes the new compare value from the current effective
  /// counter. `armTimerCompareAfterTimerValueWrite` is the host-side exact
  /// model used when composition needs to know that value.
  @_semantics("tarwin.context.any")
  public func armWriteGuestVirtualTimerValue(_ timerValueRaw: UInt64) {
    writeCNTVTimerValue(timerValueRaw)
  }

  /// Program the physical timer through its architectural relative-value
  /// interface.
  @_semantics("tarwin.context.any")
  public func armWriteGuestPhysicalTimerValue(_ timerValueRaw: UInt64) {
    writeCNTPTimerValue(timerValueRaw)
  }

  /// Raw architectural relative-value reads. They are dynamic views derived
  /// from compare and counter state, not independent stored state; capture
  /// and migration use CVAL so the value cannot move beneath the snapshot.
  @_semantics("tarwin.context.any")
  public func armReadGuestVirtualTimerValue() -> UInt64 { readCNTVTimerValue() }

  @_semantics("tarwin.context.any")
  public func armReadGuestPhysicalTimerValue() -> UInt64 { readCNTPTimerValue() }

  /// Replace exactly the guest timer access-policy field of CNTHCTL_EL2 and
  /// prove that field by readback. Other fields are deliberately masked out
  /// of the equality proof because user counter grants, event streams and
  /// enhanced counter virtualization are independently owned machine state.
  @_semantics("tarwin.context.any")
  public func armPublishGuestTimerAccessPolicy(_ policy: ArmGuestTimerAccessPolicy) -> Bool {
    let current = readCNTHCTL()
    writeCNTHCTL(armGuestTimerAccessControlWriteValue(current: current, policy: policy))
    return (readCNTHCTL() & ArmGuestTimerAccessPolicy.controlledBits) == policy.encodedBits
  }
#endif
