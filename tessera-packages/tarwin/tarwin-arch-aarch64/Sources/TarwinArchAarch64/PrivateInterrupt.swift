/// Private-peripheral interrupt ownership through a GICv3 redistributor.
///
/// A PPI is per-CPU interrupt-controller state: its group, trigger, priority,
/// pending latch, active state and enable bit live in the redistributor's SGI
/// frame, never in the shared distributor. Tarwin uses these lines for the
/// architectural timers, PMU overflow and statistical-profiling buffer
/// interrupts described by firmware. This file owns the architectural
/// register geometry and the exact masked-install/mask/complete transitions;
/// binding an `Interrupt` object, servicing the PMU or profiling source and
/// serializing the redistributor against other per-CPU owners remain
/// composition responsibilities.

/// One indexed private-interrupt register class in the redistributor's SGI
/// frame. The architectural files are contiguous across SGIs, ordinary PPIs
/// and extended PPIs; zero-based linear indices, not raw INTIDs, select the
/// register word. That distinction is what makes extended PPIs safe: INTID
/// 1056 is bit 32 of the private register file, not bit 1056.
public enum ArmGICPrivateRegisterKind: UInt8, Sendable {
  case group = 0
  case groupModifier = 1
  case enableSet = 2
  case enableClear = 3
  case pendingSet = 4
  case pendingClear = 5
  case activeSet = 6
  case activeClear = 7

  /// Base byte offset of this register file from SGI_base.
  @_semantics("tarwin.context.any")
  public var baseOffset: UInt64 {
    switch self {
    case .group: return 0x0080
    case .enableSet: return 0x0100
    case .enableClear: return 0x0180
    case .pendingSet: return 0x0200
    case .pendingClear: return 0x0280
    case .activeSet: return 0x0300
    case .activeClear: return 0x0380
    case .groupModifier: return 0x0d00
    }
  }
}

/// Whether `id` is a PPI rather than an SGI, SPI, extended SPI or LPI. SGIs
/// are the kernel's fixed IPI namespace and are never assignable through the
/// private-line owner in this file, even though they share the same physical
/// redistributor register file.
@_semantics("tarwin.context.any")
public func armGICIsPrivatePeripheralLine(_ id: UInt32) -> Bool {
  guard let kind = armGICInterruptClass(id) else { return false }
  return kind == .ppi || kind == .extendedPPI
}

/// Byte offset and bit mask of one indexed private-interrupt register.
/// Nil means the INTID is outside the private register file or the register
/// kind cannot be indexed for it. The caller still has to prove through
/// `armGICPrivateInterruptImplemented` that this redistributor implements an
/// extended PPI before using the location.
@_semantics("tarwin.context.any")
public func armGICPrivateIndexedOffset(
  for id: UInt32, kind: ArmGICPrivateRegisterKind
) -> (offset: UInt64, mask: UInt32)? {
  guard armGICIsPrivatePeripheralLine(id), let bit = armGICPrivateRegisterBit(id)
  else { return nil }
  return (kind.baseOffset + UInt64(bit.word) * 4, bit.mask)
}

/// Byte offset and field index of one PPI's two-bit GICR_ICFGR field. The
/// linear private-register index continues past ordinary PPIs into the
/// extended-PPI range, so extended configuration words follow ICFGR1 without
/// a numbering discontinuity.
@_semantics("tarwin.context.any")
public func armGICPrivateConfigurationOffset(
  for id: UInt32
) -> (offset: UInt64, indexInWord: UInt8)? {
  guard armGICIsPrivatePeripheralLine(id), let bit = armGICPrivateRegisterBit(id)
  else { return nil }
  let linear = bit.word * 32 + UInt32(bit.mask.trailingZeroBitCount)
  return (0x0c00 + UInt64(linear / 16) * 4, UInt8(linear & 15))
}

/// Byte offset of one PPI priority byte from SGI_base. GICR_IPRIORITYR is a
/// byte array in the same linear private-interrupt order as the bit-indexed
/// registers. The byte is not width-validated here because the implemented
/// priority width is CPU-interface evidence owned by `ArmGICPrioritySpace`.
@_semantics("tarwin.context.any")
public func armGICPrivatePriorityOffset(for id: UInt32) -> UInt64? {
  guard armGICIsPrivatePeripheralLine(id), let bit = armGICPrivateRegisterBit(id)
  else { return nil }
  let linear = bit.word * 32 + UInt32(bit.mask.trailingZeroBitCount)
  return 0x0400 + UInt64(linear)
}

/// Architectural encoding of a private line's two-bit ICFGR field. Bit 1 is
/// the edge-trigger selector. Bit 0 is the NSE bit and must remain clear for
/// Tarwin's non-secure Group-1 use; encodings with it set are malformed for
/// this composition rather than a polarity or trigger variant.
@_semantics("tarwin.context.any")
public func armGICPrivateTriggerBits(_ trigger: ArmGICTrigger) -> UInt8 {
  trigger == .edge ? 2 : 0
}

/// Decode a two-bit ICFGR field read from hardware. Zero and two are the
/// exact Tarwin level and edge encodings. One and three preserve their raw
/// evidence as nil: silently treating bit zero as irrelevant would hide a
/// secure-state routing fact the kernel did not program.
@_semantics("tarwin.context.any")
public func armGICPrivateTrigger(bits: UInt8) -> ArmGICTrigger? {
  switch bits {
  case 0: return .level
  case 2: return .edge
  default: return nil
  }
}

/// The redistributor register operations consumed by the private-line
/// transitions. Offsets are relative to this CPU's SGI_base frame. A
/// conforming machine exposes live hardware state, including asynchronous
/// pending and active bits; it must not cache those bits across a transition.
public protocol ArmGICPrivateInterruptMachine {
  @_semantics("tarwin.context.any")
  mutating func readRedistributorTyper() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func readRedistributorControl() -> UInt32
  @_semantics("tarwin.context.any")
  mutating func readPrivateWord(at offset: UInt64) -> UInt32
  @_semantics("tarwin.context.any")
  mutating func writePrivateWord(at offset: UInt64, _ value: UInt32)
  @_semantics("tarwin.context.any")
  mutating func readPrivateByte(at offset: UInt64) -> UInt8
  @_semantics("tarwin.context.any")
  mutating func writePrivateByte(at offset: UInt64, _ value: UInt8)
  /// The barrier that orders redistributor writes before a dependent read or
  /// interrupt-controller operation. On hardware this is the same MMIO sync
  /// primitive used by other GIC sequences.
  @_semantics("tarwin.context.any")
  mutating func synchronizePrivateInterruptWrites()
}

/// One read-back snapshot of a PPI in one redistributor. Pending and active
/// are live facts, not ownership metadata: a level input can assert while the
/// line is correctly owned, and an edge can arrive after the line has been
/// drained. The ownership decision uses the mutable configuration state.
public struct ArmGICPrivateLineState: Equatable, Sendable {
  public let enabled: Bool
  public let pending: Bool
  public let active: Bool
  public let group1: Bool
  public let groupModifier: Bool
  public let priority: UInt8
  public let configurationBits: UInt8

  @_semantics("tarwin.context.any")
  public init(
    enabled: Bool, pending: Bool, active: Bool, group1: Bool,
    groupModifier: Bool, priority: UInt8, configurationBits: UInt8
  ) {
    self.enabled = enabled
    self.pending = pending
    self.active = active
    self.group1 = group1
    self.groupModifier = groupModifier
    self.priority = priority
    self.configurationBits = configurationBits
  }

  /// The trigger encoded by the field when it is one of Tarwin's exact
  /// non-secure encodings; nil when bit zero is set or the field is reserved.
  @_semantics("tarwin.context.any")
  public var trigger: ArmGICTrigger? { armGICPrivateTrigger(bits: configurationBits) }

  /// Evidence that firmware or another kernel owner has already programmed
  /// the mutable controller state. A pending level input is deliberately not
  /// foreign evidence: it is a physical signal the first owner may have to
  /// service. A pending edge is not foreign evidence either at cold install;
  /// it can be overflow evidence generated before the kernel took ownership
  /// and is drained before publication. Enabled, active, non-reset group,
  /// nonzero priority, malformed configuration or an already selected edge
  /// trigger are ownership evidence because no correct unused line has them.
  @_semantics("tarwin.context.any")
  public var hasForeignOwnerEvidence: Bool {
    enabled || active || group1 || groupModifier || priority != 0 || configurationBits != 0
  }

  /// Read the live state of an implemented PPI. Nil means the INTID is not a
  /// private line or this redistributor's PPInum evidence does not implement
  /// it. Reserved PPInum evidence refuses even ordinary PPIs because the
  /// register-file shape itself cannot be trusted.
  @_semantics("tarwin.context.any")
  public static func observe<M: ArmGICPrivateInterruptMachine>(
    _ interruptID: UInt32, machine: inout M
  ) -> ArmGICPrivateLineState? {
    let typer = ArmGICRedistributorTyper(rawValue: machine.readRedistributorTyper())
    guard armGICPrivateInterruptImplemented(interruptID, typer: typer),
      armGICIsPrivatePeripheralLine(interruptID),
      let enable = armGICPrivateIndexedOffset(for: interruptID, kind: .enableSet),
      let pending = armGICPrivateIndexedOffset(for: interruptID, kind: .pendingSet),
      let active = armGICPrivateIndexedOffset(for: interruptID, kind: .activeSet),
      let group = armGICPrivateIndexedOffset(for: interruptID, kind: .group),
      let modifier = armGICPrivateIndexedOffset(for: interruptID, kind: .groupModifier),
      let priorityOffset = armGICPrivatePriorityOffset(for: interruptID),
      let configuration = armGICPrivateConfigurationOffset(for: interruptID)
    else { return nil }

    let configurationWord = machine.readPrivateWord(at: configuration.offset)
    let configurationShift = UInt32(configuration.indexInWord) * 2
    return ArmGICPrivateLineState(
      enabled: machine.readPrivateWord(at: enable.offset) & enable.mask != 0,
      pending: machine.readPrivateWord(at: pending.offset) & pending.mask != 0,
      active: machine.readPrivateWord(at: active.offset) & active.mask != 0,
      group1: machine.readPrivateWord(at: group.offset) & group.mask != 0,
      groupModifier: machine.readPrivateWord(at: modifier.offset) & modifier.mask != 0,
      priority: machine.readPrivateByte(at: priorityOffset),
      configurationBits: UInt8((configurationWord >> configurationShift) & 3))
  }
}

/// One assignable PPI on one CPU. The value carries the firmware or
/// composition facts needed for every later mask and completion operation.
/// The CPU's redistributor is deliberately not stored: private state must be
/// programmed only on the CPU that owns the line, and storing a frame here
/// would make accidental cross-CPU mutation look like ordinary use.
public struct ArmGICPrivateLine: Equatable, Sendable {
  public let interruptID: UInt32
  public let trigger: ArmGICTrigger
  public let priority: UInt8

  /// Admit a private line for exact programming. Nil means the INTID is not
  /// a PPI, the redistributor does not implement it (or reports reserved PPI
  /// geometry), or `priority` is not canonical for the CPU-interface priority
  /// space. Trigger polarity is not encoded here because the GIC trigger
  /// field has no polarity bit; electrical polarity remains firmware evidence
  /// beside the line user.
  @_semantics("tarwin.context.any")
  public init?(
    interruptID: UInt32,
    trigger: ArmGICTrigger,
    priority: UInt8,
    redistributorTyper: ArmGICRedistributorTyper,
    prioritySpace: ArmGICPrioritySpace
  ) {
    guard armGICIsPrivatePeripheralLine(interruptID),
      armGICPrivateInterruptImplemented(interruptID, typer: redistributorTyper),
      prioritySpace.canonicalPriority(priority) != nil
    else { return nil }
    self.interruptID = interruptID
    self.trigger = trigger
    self.priority = priority
  }

  /// The exact installed controller state, ignoring the input-sensitive
  /// pending bit of a level-triggered line. Any other live-state difference
  /// means the programming sequence did not take or another owner intervened.
  @_semantics("tarwin.context.any")
  public func matchesMaskedInstall(_ state: ArmGICPrivateLineState) -> Bool {
    guard !state.enabled, !state.active, state.group1, !state.groupModifier,
      state.priority == priority, state.configurationBits == armGICPrivateTriggerBits(trigger)
    else { return false }
    return trigger == .level || !state.pending
  }

  /// Whether the live redistributor evidence still implements this line.
  @_semantics("tarwin.context.any")
  public func implemented<M: ArmGICPrivateInterruptMachine>(in machine: inout M) -> Bool {
    let typer = ArmGICRedistributorTyper(rawValue: machine.readRedistributorTyper())
    return armGICPrivateInterruptImplemented(interruptID, typer: typer)
  }
}

/// One bounded completion check of GICR_CTLR.RWP. The caller supplies the
/// retry bound so this primitive remains usable in interrupt-owning paths
/// with an explicit latency budget. False means the controller did not
/// complete a prior write inside that budget.
@_semantics("tarwin.context.any")
public func armGICPrivateWritesSettled<M: ArmGICPrivateInterruptMachine>(
  machine: inout M, polls: UInt32
) -> Bool {
  var remaining = polls
  while machine.readRedistributorControl() & ArmGICRedistributorControl.registerWritePending != 0 {
    guard remaining != 0 else { return false }
    remaining &-= 1
  }
  return true
}

extension ArmGICPrivateLine {
  /// Write the enable-set or enable-clear bit for this line and prove both
  /// register-write completion and the resulting enable state. False leaves
  /// ownership with the caller; it never means the line is safe to use.
  @_semantics("tarwin.context.any")
  public func setEnabled<M: ArmGICPrivateInterruptMachine>(
    _ enabled: Bool, machine: inout M, registerWritePolls: UInt32
  ) -> Bool {
    guard implemented(in: &machine),
      let field = armGICPrivateIndexedOffset(
        for: interruptID, kind: enabled ? .enableSet : .enableClear)
    else { return false }
    machine.writePrivateWord(at: field.offset, field.mask)
    machine.synchronizePrivateInterruptWrites()
    guard armGICPrivateWritesSettled(machine: &machine, polls: registerWritePolls),
      let state = ArmGICPrivateLineState.observe(interruptID, machine: &machine),
      state.enabled == enabled
    else { return false }
    return true
  }

  /// Mask this line at the redistributor. This is the controller half of the
  /// section 18.2 interrupt-object handoff: the PMU, timer or profiling source
  /// is quiesced separately, while this operation stops further CPU delivery.
  @_semantics("tarwin.context.any")
  public func mask<M: ArmGICPrivateInterruptMachine>(
    machine: inout M, registerWritePolls: UInt32
  ) -> Bool {
    setEnabled(false, machine: &machine, registerWritePolls: registerWritePolls)
  }

  /// Re-enable the line after the driver-owned work is complete. Completion
  /// deliberately does not clear the controller pending latch: for an edge a
  /// new architectural edge may have arrived while the interrupt was masked,
  /// and dropping it would lose exactly the event the driver has not yet
  /// consumed. The device or PMU source is drained by its owner before this
  /// unmask; a still-signaled level input simply re-pends correctly.
  @_semantics("tarwin.context.any")
  public func complete<M: ArmGICPrivateInterruptMachine>(
    machine: inout M, registerWritePolls: UInt32
  ) -> Bool {
    setEnabled(true, machine: &machine, registerWritePolls: registerWritePolls)
  }

  /// Drain the pending latch during cold ownership establishment. This is
  /// not an interrupt-completion operation. False means the write did not
  /// settle or the latch remains set; for a level input that can mean the
  /// physical source is still asserted, and for an edge it can mean either a
  /// failed write or a genuinely newer edge. The caller distinguishes those
  /// through the source's own status.
  @_semantics("tarwin.context.any")
  public func drainPendingBeforePublication<M: ArmGICPrivateInterruptMachine>(
    machine: inout M, registerWritePolls: UInt32
  ) -> Bool {
    guard implemented(in: &machine),
      let field = armGICPrivateIndexedOffset(for: interruptID, kind: .pendingClear)
    else { return false }
    machine.writePrivateWord(at: field.offset, field.mask)
    machine.synchronizePrivateInterruptWrites()
    guard armGICPrivateWritesSettled(machine: &machine, polls: registerWritePolls),
      let state = ArmGICPrivateLineState.observe(interruptID, machine: &machine),
      !state.pending
    else { return false }
    return true
  }

  /// Cold-install this PPI with its enable bit clear. The sequence first
  /// requires unused-owner evidence, then masks the line, assigns non-secure
  /// Group 1, publishes priority and trigger, drains pre-ownership pending
  /// evidence and proves every mutable field by readback after bounded
  /// redistributor write completion. A level input may legitimately remain
  /// pending because it follows its physical source; an edge input may not.
  ///
  /// The caller serializes the redistributor because group, modifier and
  /// trigger fields are shared read-modify-write registers. False means the
  /// line was not proved installed; partial controller state is never
  /// treated as usable evidence.
  @_semantics("tarwin.context.any")
  public func installMasked<M: ArmGICPrivateInterruptMachine>(
    machine: inout M, registerWritePolls: UInt32
  ) -> Bool {
    guard implemented(in: &machine),
      let initial = ArmGICPrivateLineState.observe(interruptID, machine: &machine),
      !initial.hasForeignOwnerEvidence,
      let enableClear = armGICPrivateIndexedOffset(for: interruptID, kind: .enableClear),
      let group = armGICPrivateIndexedOffset(for: interruptID, kind: .group),
      let modifier = armGICPrivateIndexedOffset(for: interruptID, kind: .groupModifier),
      let pendingClear = armGICPrivateIndexedOffset(for: interruptID, kind: .pendingClear),
      let priorityOffset = armGICPrivatePriorityOffset(for: interruptID),
      let configuration = armGICPrivateConfigurationOffset(for: interruptID)
    else { return false }

    machine.writePrivateWord(at: enableClear.offset, enableClear.mask)
    machine.synchronizePrivateInterruptWrites()
    guard armGICPrivateWritesSettled(machine: &machine, polls: registerWritePolls)
    else { return false }

    let modifierValue = machine.readPrivateWord(at: modifier.offset) & ~modifier.mask
    machine.writePrivateWord(at: modifier.offset, modifierValue)
    let groupValue = machine.readPrivateWord(at: group.offset) | group.mask
    machine.writePrivateWord(at: group.offset, groupValue)
    machine.writePrivateByte(at: priorityOffset, priority)

    let configurationWord = machine.readPrivateWord(at: configuration.offset)
    guard
      let updatedConfiguration = armGICConfigurationWrite(
        current: configurationWord, indexInWord: configuration.indexInWord, trigger: trigger)
    else { return false }
    machine.writePrivateWord(at: configuration.offset, updatedConfiguration)
    machine.writePrivateWord(at: pendingClear.offset, pendingClear.mask)
    machine.synchronizePrivateInterruptWrites()
    guard armGICPrivateWritesSettled(machine: &machine, polls: registerWritePolls),
      let final = ArmGICPrivateLineState.observe(interruptID, machine: &machine),
      matchesMaskedInstall(final)
    else { return false }
    return true
  }
}

/// Fixed-size assignment of the scarce PPI namespace. SGIs are excluded
/// because Tarwin's kernel IPIs own them; SPIs and LPIs are outside this
/// redistributor-local namespace. The bitmap is machine policy for one CPU
/// set, not a substitute for programming each CPU's redistributor: callers
/// use it to prove that the performance overflow, profiling-buffer and timer
/// owners do not claim the same architectural PPI before any register write.
public struct ArmGICPrivateInterruptAllocation: Equatable, Sendable {
  public private(set) var ordinaryMask: UInt32 = 0
  public private(set) var extendedMask: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private func bit(for id: UInt32) -> (extended: Bool, mask: UInt64)? {
    guard let kind = armGICInterruptClass(id) else { return nil }
    switch kind {
    case .ppi:
      return (false, UInt64(1) << (id - 16))
    case .extendedPPI:
      return (true, UInt64(1) << (id - 1056))
    case .sgi, .spi, .extendedSPI, .lpi:
      return nil
    }
  }

  @_semantics("tarwin.context.any")
  public func contains(_ id: UInt32) -> Bool {
    guard let bit = bit(for: id) else { return false }
    return bit.extended ? extendedMask & bit.mask != 0 : ordinaryMask & UInt32(bit.mask) != 0
  }

  /// Claim one PPI exactly once. False means the ID is outside the assignable
  /// PPI namespace or is already claimed; the allocation is unchanged in both
  /// cases so failure cannot drop another owner's claim.
  @_semantics("tarwin.context.any")
  public mutating func claim(_ id: UInt32) -> Bool {
    guard let bit = bit(for: id), !contains(id) else { return false }
    if bit.extended { extendedMask |= bit.mask } else { ordinaryMask |= UInt32(bit.mask) }
    return true
  }

  /// Release one previously claimed PPI. Releasing an unclaimed or invalid
  /// line is deliberately false rather than a no-op success: interrupt-owner
  /// teardown must account for exactly the claims it made.
  @_semantics("tarwin.context.any")
  public mutating func release(_ id: UInt32) -> Bool {
    guard let bit = bit(for: id), contains(id) else { return false }
    if bit.extended { extendedMask &= ~bit.mask } else { ordinaryMask &= ~UInt32(bit.mask) }
    return true
  }

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { ordinaryMask == 0 && extendedMask == 0 }
}

/// Which performance-architecture source a firmware-described PPI carries.
public enum ArmPerformanceInterruptKind: UInt8, Equatable, Sendable {
  /// The per-CPU PMU overflow interrupt. On aarch64 this one architectural
  /// line can carry hard-lockup and profiling counter overflows, so it is
  /// routed at the watchdog priority; the PMU overflow-status bits, not the
  /// GIC priority byte, attribute the event.
  case pmuOverflow = 0
  /// The SPE statistical-profiling buffer interrupt. It is profiling-only
  /// evidence and uses the profiling priority of Tarwin's pseudo-NMI policy.
  case statisticalProfilingBuffer = 1
}

/// One firmware-admitted performance PPI and the exact private-line program
/// Tarwin gives it. `sourceActiveLow` is retained because it is part of the
/// firmware interrupt evidence even though the GIC's ICFGR encoding has no
/// polarity bit; electrical inversion is a property of the wire before the
/// controller input.
public struct ArmPerformanceInterruptBinding: Equatable, Sendable {
  public let kind: ArmPerformanceInterruptKind
  public let line: ArmGICPrivateLine
  public let sourceActiveLow: Bool

  /// Admit firmware's performance interrupt under Tarwin's pseudo-NMI
  /// policy. PMU overflow uses the watchdog priority because that line also
  /// carries hard-lockup evidence; SPE uses the profiling priority. A
  /// statistical-profiling interrupt is level-sensitive architectural
  /// evidence, so an edge-triggered firmware statement is refused instead of
  /// being programmed as a different wire.
  @_semantics("tarwin.context.any")
  public init?(
    kind: ArmPerformanceInterruptKind,
    firmware interrupt: ArmFirmwareInterrupt,
    redistributorTyper: ArmGICRedistributorTyper,
    prioritySpace: ArmGICPrioritySpace,
    pseudoNMIPolicy policy: ArmGICPseudoNMIPolicy
  ) {
    guard interrupt.isPrivatePeripheral else { return nil }
    if kind == .statisticalProfilingBuffer, interrupt.edgeTriggered { return nil }
    let priority = kind == .pmuOverflow ? policy.watchdogPriority : policy.profilingPriority
    guard
      let line = ArmGICPrivateLine(
        interruptID: interrupt.interruptID,
        trigger: interrupt.edgeTriggered ? .edge : .level,
        priority: priority,
        redistributorTyper: redistributorTyper,
        prioritySpace: prioritySpace)
    else { return nil }
    self.kind = kind
    self.line = line
    sourceActiveLow = interrupt.activeLow
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load8") private func privateMMIORead8(_ address: UInt64) -> UInt8
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load32") private func privateMMIORead32(_ address: UInt64) -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load64") private func privateMMIORead64(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store8") private func privateMMIOWrite8(_ address: UInt64, _ value: UInt8)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store32") private func privateMMIOWrite32(_ address: UInt64, _ value: UInt32)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_sync") private func privateMMIOSync()

  /// The calling CPU's redistributor as a private-interrupt machine. The
  /// value is a thin typed MMIO endpoint: the owner supplies the mapped RD_base
  /// frame and guarantees that the frame remains mapped and CPU-local for the
  /// duration of every operation.
  public struct ArmGICPrivateInterruptMMIO: ArmGICPrivateInterruptMachine {
    public let rdBase: UInt64

    @_semantics("tarwin.context.any")
    public var sgiBase: UInt64 { rdBase + 65536 }

    @_semantics("tarwin.context.any")
    public init?(rdBase: UInt64) {
      guard rdBase != 0, rdBase & 4095 == 0 else { return nil }
      self.rdBase = rdBase
    }

    @_semantics("tarwin.context.any")
    public mutating func readRedistributorTyper() -> UInt64 {
      privateMMIORead64(rdBase + ArmGICRedistributorOffset.typer.rawValue)
    }

    @_semantics("tarwin.context.any")
    public mutating func readRedistributorControl() -> UInt32 {
      privateMMIORead32(rdBase + ArmGICRedistributorOffset.control.rawValue)
    }

    @_semantics("tarwin.context.any")
    public mutating func readPrivateWord(at offset: UInt64) -> UInt32 {
      privateMMIORead32(sgiBase + offset)
    }

    @_semantics("tarwin.context.any")
    public mutating func writePrivateWord(at offset: UInt64, _ value: UInt32) {
      privateMMIOWrite32(sgiBase + offset, value)
    }

    @_semantics("tarwin.context.any")
    public mutating func readPrivateByte(at offset: UInt64) -> UInt8 {
      privateMMIORead8(sgiBase + offset)
    }

    @_semantics("tarwin.context.any")
    public mutating func writePrivateByte(at offset: UInt64, _ value: UInt8) {
      privateMMIOWrite8(sgiBase + offset, value)
    }

    @_semantics("tarwin.context.any")
    public mutating func synchronizePrivateInterruptWrites() {
      privateMMIOSync()
    }
  }
#endif
