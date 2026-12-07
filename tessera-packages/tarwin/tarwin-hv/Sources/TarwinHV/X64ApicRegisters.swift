// §23.4 the guest-visible local APIC: the register page of xAPIC mode, the
// MSR range of x2APIC mode, interrupt acceptance and priority, and the
// interprocessor interrupts a guest sends through the command register,
// including the INIT and startup messages that bring up its other CPUs.
//
// Value-only like the rest of the controller: the caller holds the virtual
// interrupt-controller lock, supplies time to the timer, and applies the
// effects (`X64IpiEffect`) to the vCPUs they name.



public enum X64ApicMode: Sendable { case disabled, xapic, x2apic }

public enum X64IpiKind: Sendable { case fixed, lowestPriority, smi, nmi, initialize, startup }

public enum X64IpiShorthand: UInt32, Sendable {
  case none = 0
  case current = 1
  case allIncludingSelf = 2
  case allExcludingSelf = 3
}

/// One command-register message, decoded.
public struct X64Ipi: Equatable, Sendable {
  public let kind: X64IpiKind
  public let vector: UInt8
  public let logical: Bool
  public let levelTriggered: Bool
  public let shorthand: X64IpiShorthand
  /// Eight bits from an xAPIC sender, 32 from an x2APIC sender (`wide`).
  public let destination: UInt32
  public let wide: Bool

  /// Nil for the encodings that send nothing: a reserved delivery mode, and
  /// the INIT level de-assert that only synchronized arbitration IDs on
  /// processors older than any this APIC presents.
  public init?(command: UInt64, wide: Bool) {
    switch (command >> 8) & 7 {
    case 0: kind = .fixed
    case 1: kind = .lowestPriority
    case 2: kind = .smi
    case 4: kind = .nmi
    case 5:
      if command & (1 << 15) != 0 && command & (1 << 14) == 0 { return nil }
      kind = .initialize
    case 6: kind = .startup
    default: return nil
    }
    vector = UInt8(command & 0xff)
    logical = command & (1 << 11) != 0
    levelTriggered = command & (1 << 15) != 0
    shorthand = X64IpiShorthand(rawValue: UInt32((command >> 18) & 3)) ?? .none
    destination = wide ? UInt32(command >> 32) : UInt32(command >> 56) & 0xff
    self.wide = wide
  }
}

/// What a register write asks of the caller.
public enum X64ApicWrite: Equatable, Sendable {
  /// Stored; nothing else to do.
  case done
  /// The access does not exist in the current mode: #GP in x2APIC mode. In
  /// xAPIC mode a bad offset is recorded in the error status instead.
  case fault
  /// The guest sent this message; route it with `X64ApicBus.send`.
  case send(X64Ipi)
  /// The guest ended service of `vector`; a level-triggered one is reported
  /// so a VMM-side source can be re-sampled.
  case endOfInterrupt(vector: UInt8, levelTriggered: Bool)
}

public struct X64LocalApicRegisters: Sendable {
  public static let defaultBase: UInt64 = 0xfee0_0000
  /// MSR numbers this model owns besides the x2APIC range 0x800...0x8ff.
  public static let baseMsr: UInt32 = 0x1b
  public static let tscDeadlineMsr: UInt32 = 0x6e0

  /// The identifier the machine gave this CPU; x2APIC mode reports it whole.
  public let identifier: UInt32
  public let bootProcessor: Bool
  public private(set) var mode: X64ApicMode = .xapic
  public private(set) var taskPriority: UInt32 = 0
  public private(set) var logicalDestination: UInt32 = 0
  public private(set) var destinationFormat: UInt32 = 0xffff_ffff
  public private(set) var spurious: UInt32 = 0xff
  public private(set) var pending = VectorSet()
  public private(set) var inService = VectorSet()
  public private(set) var triggerMode = VectorSet()
  public private(set) var timer = X64ApicTimer()
  /// A non-maskable interrupt accepted and not yet taken by the vCPU.
  public private(set) var nmiPending = false
  private var errorPending: UInt32 = 0
  private var errorVisible: UInt32 = 0
  private var command: UInt64 = 0
  // CMCI, thermal, performance, LINT0, LINT1, error; the timer has its own.
  private var lvtMachineCheck: UInt32 = 1 << 16
  private var lvtThermal: UInt32 = 1 << 16
  private var lvtPerformance: UInt32 = 1 << 16
  private var lvtLint0: UInt32 = 1 << 16
  private var lvtLint1: UInt32 = 1 << 16
  private var lvtError: UInt32 = 1 << 16

  public init?(identifier: UInt32, bootProcessor: Bool) {
    guard identifier != 0xffff_ffff else { return nil }
    self.identifier = identifier
    self.bootProcessor = bootProcessor
    _ = timer.writeLvt(1 << 16)
  }

  /// The identifier in xAPIC mode: eight bits, 0xff the broadcast. A CPU
  /// whose identifier does not fit has none and is addressed only once it
  /// is in x2APIC mode.
  public var xapicIdentifier: UInt32? { identifier < 0xff ? identifier : nil }

  public var softwareEnabled: Bool { mode != .disabled && spurious & (1 << 8) != 0 }

  // MARK: IA32_APIC_BASE

  public var base: UInt64 {
    Self.defaultBase | (bootProcessor ? 1 << 8 : 0) | (mode == .x2apic ? 1 << 10 : 0)
      | (mode != .disabled ? 1 << 11 : 0)
  }

  /// The mode transitions the architecture defines: disabled to xAPIC,
  /// xAPIC to x2APIC, and either back to disabled. The page does not move
  /// and the boot-processor flag does not change. False is #GP.
  public mutating func writeBase(_ value: UInt64) -> Bool {
    let enable = value & (1 << 11) != 0
    let extended = value & (1 << 10) != 0
    guard value & ~UInt64(0xd00) == Self.defaultBase,
      (value & (1 << 8) != 0) == bootProcessor
    else { return false }
    let next: X64ApicMode = enable ? (extended ? .x2apic : .xapic) : .disabled
    guard enable || !extended else { return false }
    if next == mode { return true }
    switch (mode, next) {
    case (.disabled, .xapic), (.xapic, .x2apic): break
    case (_, .disabled): break
    default: return false
    }
    if next == .disabled || mode == .disabled { resetRegisters() }
    mode = next
    if next == .x2apic {
      logicalDestination = (identifier >> 4) << 16 | 1 << (identifier & 15)
    }
    return true
  }

  /// INIT and power-on: the registers return to their reset values. INIT
  /// keeps the mode and the identifier; power-on returns to xAPIC mode.
  public mutating func reset(powerOn: Bool) {
    if powerOn { mode = .xapic }
    resetRegisters()
    if mode == .x2apic {
      logicalDestination = (identifier >> 4) << 16 | 1 << (identifier & 15)
    }
  }

  private mutating func resetRegisters() {
    taskPriority = 0
    logicalDestination = 0
    destinationFormat = 0xffff_ffff
    spurious = 0xff
    pending = VectorSet()
    inService = VectorSet()
    triggerMode = VectorSet()
    timer = X64ApicTimer()
    _ = timer.writeLvt(1 << 16)
    nmiPending = false
    errorPending = 0
    errorVisible = 0
    command = 0
    lvtMachineCheck = 1 << 16
    lvtThermal = 1 << 16
    lvtPerformance = 1 << 16
    lvtLint0 = 1 << 16
    lvtLint1 = 1 << 16
    lvtError = 1 << 16
  }

  // MARK: Priority and acceptance

  /// The processor priority: the higher of the task priority and the class
  /// of the highest vector in service.
  public var processorPriority: UInt32 {
    let service = UInt32(inService.highest()) & 0xf0
    return taskPriority >> 4 >= service >> 4 ? taskPriority : service
  }

  /// Accept a fixed interrupt. A software-disabled APIC accepts none; a
  /// vector below 16 is a receive error, not an interrupt.
  @discardableResult
  public mutating func accept(vector: UInt8, levelTriggered: Bool) -> Bool {
    guard softwareEnabled else { return false }
    guard vector >= 16 else {
      raiseError(1 << 6)
      return false
    }
    pending.change(UInt64(vector), true)
    triggerMode.change(UInt64(vector), levelTriggered)
    return true
  }

  /// Import fixed edge-triggered interrupt-request bits hardware committed
  /// to an APICv/AVIC backing page while this CPU was not running. Bits the
  /// software model already has are idempotently unchanged; vectors below
  /// the architectural external-interrupt floor are not interrupts and make
  /// the backing evidence invalid rather than being silently discarded.
  /// Returns false when the APIC cannot accept an interrupt hardware said it
  /// committed, which is machine-state corruption and never a software retry.
  public mutating func acceptBackedEdgeInterrupts(_ vectors: VectorSet) -> Bool {
    guard vectors.a & 0xffff == 0 else { return false }
    let external = vectors.a & ~0xffff | vectors.b | vectors.c | vectors.d
    guard external == 0 || softwareEnabled else { return false }
    var vector: UInt64 = 16
    while vector < 256 {
      if bit(vectors, vector) {
        pending.change(vector, true)
        triggerMode.change(vector, false)
      }
      vector += 1
    }
    return true
  }

  /// Synchronize delivery state with an Intel APICv backing page after an
  /// entry. `requested` and `inService` are the hardware bitmaps as they now
  /// stand. New request bits are hardware-committed fixed edges; a software
  /// request absent from the backing page was consumed by virtual-interrupt
  /// delivery (and is in service when the interrupt has not yet ended), while
  /// a software in-service bit absent there was ended by virtualized EOI.
  /// The whole transition is validated and then committed so corrupt backing
  /// evidence cannot leave a half-synchronized APIC.
  public mutating func synchronizeBackedDelivery(
    requested: VectorSet, inService backedService: VectorSet
  ) -> Bool {
    guard requested.a & 0xffff == 0, backedService.a & 0xffff == 0 else { return false }
    var next = self
    guard next.acceptBackedEdgeInterrupts(requested) else { return false }
    var vector: UInt64 = 16
    while vector < 256 {
      let backedRequest = bit(requested, vector)
      let backedActive = bit(backedService, vector)
      if bit(next.pending, vector), !backedRequest {
        next.pending.change(vector, false)
        if backedActive { next.inService.change(vector, true) }
      }
      if bit(next.inService, vector), !backedActive {
        next.inService.change(vector, false)
      }
      vector += 1
    }
    self = next
    return true
  }

  /// Complete an EOI hardware already committed to a backing page. The exit
  /// qualification names the vector even when boundary synchronization has
  /// already observed its ISR bit clear, so this operation remains exactly
  /// once and still reports the level-triggered resampling effect.
  public mutating func endBackedInterrupt(vector: UInt8) -> X64ApicWrite {
    guard vector >= 16 else { return .fault }
    let vector64 = UInt64(vector)
    let level = bit(triggerMode, vector64)
    if bit(inService, vector64) { inService.change(vector64, false) }
    return .endOfInterrupt(vector: vector, levelTriggered: level)
  }

  public mutating func acceptNmi() { if mode != .disabled { nmiPending = true } }

  /// Take the pending non-maskable interrupt for injection.
  public mutating func takeNmi() -> Bool {
    defer { nmiPending = false }
    return nmiPending
  }

  /// The vector the vCPU would take now if it can take interrupts.
  public var deliverable: UInt8? {
    let vector = pending.highest()
    guard softwareEnabled, vector != 0, UInt32(vector) >> 4 > processorPriority >> 4 else {
      return nil
    }
    return UInt8(vector)
  }

  /// The vCPU takes the deliverable vector: it moves from pending to in
  /// service.
  public mutating func acknowledge() -> UInt8? {
    guard let vector = deliverable else { return nil }
    pending.change(UInt64(vector), false)
    inService.change(UInt64(vector), true)
    return vector
  }

  private mutating func endOfInterrupt() -> X64ApicWrite {
    let vector = inService.highest()
    guard vector != 0 else { return .done }
    inService.change(vector, false)
    let level = bit(triggerMode, vector)
    return .endOfInterrupt(vector: UInt8(vector), levelTriggered: level)
  }

  private mutating func raiseError(_ bits: UInt32) {
    let fresh = errorPending & bits == 0
    errorPending |= bits
    // The error interrupt is itself a fixed interrupt through its LVT.
    if fresh, lvtError & (1 << 16) == 0, lvtError & 0xff >= 16, softwareEnabled {
      pending.change(UInt64(lvtError & 0xff), true)
      triggerMode.change(UInt64(lvtError & 0xff), false)
    }
  }

  /// Advance the timer; an expiry is accepted like any fixed interrupt.
  public mutating func advanceTimer(elapsedBusCycles: UInt64, tsc: UInt64) {
    var fired: UInt8?
    timer.update(elapsedBusCycles: elapsedBusCycles, tsc: tsc) {
      fired = $0
      return true
    }
    if let fired { accept(vector: fired, levelTriggered: false) }
  }

  /// IA32_TSC_DEADLINE: live only while the timer is in deadline mode.
  public var tscDeadline: UInt64 { timer.mode == .tscDeadline ? timer.tscDeadline : 0 }
  public mutating func writeTscDeadline(_ value: UInt64) {
    if timer.mode == .tscDeadline { timer.writeDeadline(value) }
  }

  // MARK: Registers

  private func bit(_ set: VectorSet, _ vector: UInt64) -> Bool {
    word(set, UInt32(vector / 32)) >> UInt32(vector % 32) & 1 != 0
  }
  private func word(_ set: VectorSet, _ index: UInt32) -> UInt32 {
    let pair: UInt64
    switch index / 2 {
    case 0: pair = set.a
    case 1: pair = set.b
    case 2: pair = set.c
    default: pair = set.d
    }
    return UInt32(truncatingIfNeeded: pair >> (UInt64(index % 2) * 32))
  }

  /// Register `offset` of the page (a multiple of 16 below 0x400), as either
  /// mode reads it. Nil: no such register in this mode.
  private func register(_ offset: UInt32) -> UInt32? {
    let extended = mode == .x2apic
    switch offset {
    case 0x20: return extended ? identifier : (identifier & 0xff) << 24
    case 0x30: return 0x14 | 6 << 16
    case 0x80: return taskPriority
    case 0x90: return extended ? nil : 0
    case 0xa0: return processorPriority
    case 0xd0: return logicalDestination
    case 0xe0: return extended ? nil : destinationFormat
    case 0xf0: return spurious
    case 0x100...0x170: return word(inService, (offset - 0x100) >> 4)
    case 0x180...0x1f0: return word(triggerMode, (offset - 0x180) >> 4)
    case 0x200...0x270: return word(pending, (offset - 0x200) >> 4)
    case 0x280: return errorVisible
    case 0x2f0: return lvtMachineCheck
    case 0x300: return UInt32(truncatingIfNeeded: command)
    case 0x310: return extended ? nil : UInt32(truncatingIfNeeded: command >> 32)
    case 0x320: return timer.readLvt()
    case 0x330: return lvtThermal
    case 0x340: return lvtPerformance
    case 0x350: return lvtLint0
    case 0x360: return lvtLint1
    case 0x370: return lvtError
    case 0x380: return timer.initialCount
    case 0x390: return timer.currentCount
    case 0x3e0: return timer.encodedDivide
    default: return nil
    }
  }

  /// A local-vector entry keeps its vector, delivery mode, polarity,
  /// trigger and mask; a software-disabled APIC holds every mask set.
  private func vectorEntry(_ value: UInt32, deliveryMode: Bool, pin: Bool) -> UInt32 {
    var mask: UInt32 = 0xff | 1 << 16
    if deliveryMode { mask |= 7 << 8 }
    if pin { mask |= 1 << 13 | 1 << 15 }
    return value & mask | (softwareEnabled ? 0 : 1 << 16)
  }

  private mutating func store(_ offset: UInt32, _ value: UInt32) -> X64ApicWrite {
    let extended = mode == .x2apic
    switch offset {
    case 0x20:
      // The identifier is the machine's, fixed in both modes.
      guard !extended else { return .fault }
    case 0x80:
      guard !extended || value >> 8 == 0 else { return .fault }
      taskPriority = value & 0xff
    case 0xb0:
      guard !extended || value == 0 else { return .fault }
      return endOfInterrupt()
    case 0xd0:
      guard !extended else { return .fault }
      logicalDestination = value & 0xff00_0000
    case 0xe0:
      guard !extended else { return .fault }
      destinationFormat = value | 0x0fff_ffff
    case 0xf0:
      guard !extended || value & ~UInt32(0x1ff) == 0 else { return .fault }
      spurious = value & 0x3ff
      if !softwareEnabled {
        lvtMachineCheck |= 1 << 16
        lvtThermal |= 1 << 16
        lvtPerformance |= 1 << 16
        lvtLint0 |= 1 << 16
        lvtLint1 |= 1 << 16
        lvtError |= 1 << 16
        _ = timer.writeLvt(timer.readLvt() | 1 << 16)
      }
    case 0x280:
      guard !extended || value == 0 else { return .fault }
      errorVisible = errorPending
      errorPending = 0
    case 0x2f0: lvtMachineCheck = vectorEntry(value, deliveryMode: true, pin: false)
    case 0x320:
      let entry = value & (0xff | 1 << 16 | 3 << 17) | (softwareEnabled ? 0 : 1 << 16)
      guard timer.writeLvt(entry) else { return extended ? .fault : .done }
    case 0x330: lvtThermal = vectorEntry(value, deliveryMode: true, pin: false)
    case 0x340: lvtPerformance = vectorEntry(value, deliveryMode: true, pin: false)
    case 0x350: lvtLint0 = vectorEntry(value, deliveryMode: true, pin: true)
    case 0x360: lvtLint1 = vectorEntry(value, deliveryMode: true, pin: true)
    case 0x370: lvtError = vectorEntry(value, deliveryMode: false, pin: false)
    case 0x380: timer.writeInitialCount(value)
    case 0x3e0: timer.writeDivide(value)
    default: return .fault
    }
    return .done
  }

  /// Store the command register and decode what it sends.
  private mutating func send(_ value: UInt64, wide: Bool) -> X64ApicWrite {
    // Delivery status (bit 12) is read-only and always idle.
    command = value & (wide ? 0xffff_ffff_000c_cfff : 0xff00_0000_000c_cfff)
    guard let message = X64Ipi(command: command, wide: wide) else { return .done }
    if (message.kind == .fixed || message.kind == .lowestPriority) && message.vector < 16 {
      raiseError(1 << 5)
      return .done
    }
    return .send(message)
  }

  /// Write the complete interrupt-command value the current mode exposes.
  /// xAPIC software reaches the register through two 32-bit stores, but an
  /// AVIC incomplete-IPI exit reports the whole architectural command after
  /// the second store; x2APIC software writes the whole value through its
  /// MSR. Keeping that as one operation makes the after-the-fact exit exact:
  /// no message is sent when only the destination half has changed.
  public mutating func writeInterruptCommand(_ value: UInt64) -> X64ApicWrite {
    switch mode {
    case .disabled: return .fault
    case .xapic: return send(value, wide: false)
    case .x2apic:
      // The trapped command may carry the read-only delivery-status bit;
      // every other reserved bit would have faulted the original MSR write
      // before AVIC could report this trap.
      guard value & ~(UInt64(1) << 12) & 0x0000_0000_fff3_3000 == 0 else { return .fault }
      return send(value, wide: true)
    }
  }

  // MARK: xAPIC page

  /// A 32-bit load from the page. Nil when the page is not decoded (the
  /// APIC is disabled or in x2APIC mode): the access belongs to the VMM.
  public mutating func readPage(offset: UInt64) -> UInt32? {
    guard mode == .xapic, offset < 0x1000 else { return nil }
    guard offset & 0xf == 0, offset < 0x400 else {
      raiseError(1 << 7)
      return 0
    }
    if let value = register(UInt32(offset)) { return value }
    // The write-only end-of-interrupt register reads as zero; a register
    // that does not exist also records the access as an error.
    if offset != 0xb0 { raiseError(1 << 7) }
    return 0
  }

  /// A 32-bit store to the page. Nil when the page is not decoded.
  public mutating func writePage(offset: UInt64, value: UInt32) -> X64ApicWrite? {
    guard mode == .xapic, offset < 0x1000 else { return nil }
    guard offset & 0xf == 0, offset < 0x400 else {
      raiseError(1 << 7)
      return .done
    }
    switch UInt32(offset) {
    case 0x300: return send(command & 0xffff_ffff_0000_0000 | UInt64(value), wide: false)
    case 0x310:
      command = command & 0xffff_ffff | UInt64(value & 0xff00_0000) << 32
      return .done
    // Read-only registers ignore stores.
    case 0x30, 0x90, 0xa0, 0x100...0x270, 0x390: return .done
    default:
      let result = store(UInt32(offset), value)
      guard result != .fault else {
        raiseError(1 << 7)
        return .done
      }
      return result
    }
  }

  // MARK: x2APIC MSRs

  /// RDMSR in the x2APIC range. Nil is #GP.
  public func readMsr(_ index: UInt32) -> UInt64? {
    guard mode == .x2apic, index >= 0x800, index <= 0x8ff else { return nil }
    let offset = (index - 0x800) << 4
    if offset == 0x300 { return command }
    // Write-only registers have no read form.
    guard offset != 0xb0, offset != 0x3f0, let value = register(offset) else { return nil }
    return UInt64(value)
  }

  /// WRMSR in the x2APIC range.
  public mutating func writeMsr(_ index: UInt32, value: UInt64) -> X64ApicWrite {
    guard mode == .x2apic, index >= 0x800, index <= 0x8ff else { return .fault }
    let offset = (index - 0x800) << 4
    switch offset {
    case 0x300:
      // Reserved bits, including the delivery status, must be written zero.
      guard value & 0x0000_0000_fff3_3000 == 0 else { return .fault }
      return send(value, wide: true)
    case 0x3f0:
      guard value >> 8 == 0 else { return .fault }
      guard value >= 16 else {
        raiseError(1 << 5)
        return .done
      }
      accept(vector: UInt8(value), levelTriggered: false)
      return .done
    case 0x30, 0xa0, 0x100...0x270, 0x390: return .fault
    default:
      guard value >> 32 == 0 else { return .fault }
      return store(offset, UInt32(value))
    }
  }
}

/// What a sent message does to a vCPU. The caller applies it: wakes an idle
/// vCPU, injects the NMI, resets one to its INIT state, or starts one.
public enum X64IpiEffect: Equatable, Sendable {
  /// A fixed interrupt is pending in the target's APIC.
  case interrupt(cpu: Int)
  case nmi(cpu: Int)
  /// The target is reset and waits for a startup message; it does not run.
  case initialized(cpu: Int)
  /// The target leaves wait-for-startup in real mode at `vector << 12`
  /// (code segment selector `vector << 8`, instruction pointer zero).
  case started(cpu: Int, vector: UInt8)
}

// MARK: Register set 5 (HV-028)

extension X64LocalApicRegisters {
  /// The whole register state of this CPU's APIC.
  public func capture() -> X64ApicState {
    var s = X64ApicState()
    s.words[0] = base
    s.words[1] = UInt64(taskPriority)
    s.words[2] = UInt64(logicalDestination)
    s.words[3] = UInt64(destinationFormat)
    s.words[4] = UInt64(spurious)
    s.words[5] = UInt64(errorVisible)
    s.words[6] = UInt64(errorPending)
    s.words[7] = command
    s.words[8] = UInt64(timer.readLvt())
    s.words[9] = UInt64(lvtMachineCheck)
    s.words[10] = UInt64(lvtThermal)
    s.words[11] = UInt64(lvtPerformance)
    s.words[12] = UInt64(lvtLint0)
    s.words[13] = UInt64(lvtLint1)
    s.words[14] = UInt64(lvtError)
    s.words[15] = UInt64(timer.encodedDivide)
    s.words[16] = UInt64(timer.initialCount)
    s.words[17] = UInt64(timer.currentCount)
    s.words[18] = timer.deadlineArmed ? timer.tscDeadline : 0
    s.words[19] = nmiPending ? 1 : 0
    func store(_ set: VectorSet, at: Int, _ s: inout X64ApicState) {
      s.words[at] = set.a
      s.words[at + 1] = set.b
      s.words[at + 2] = set.c
      s.words[at + 3] = set.d
    }
    store(pending, at: 20, &s)
    store(inService, at: 24, &s)
    store(triggerMode, at: 28, &s)
    return s
  }

  /// Replace the whole register state with one `capture` could have
  /// produced for this CPU. False, with nothing changed, for anything
  /// else: a base that is not this CPU's or names an undefined mode, a
  /// register bit the guest could not have set, a vector below 16
  /// requested or in service, anything held by a disabled APIC.
  public mutating func restore(_ s: X64ApicState) -> Bool {
    var next = self
    func low(_ index: Int) -> UInt32? { s.words[index] >> 32 == 0 ? UInt32(s.words[index]) : nil }
    // The base goes through the mode transitions from power-on, so only a
    // reachable mode is accepted.
    next.reset(powerOn: true)
    let base = s.words[0]
    if base != next.base {
      guard next.writeBase(base), next.base == base else { return false }
    }
    next.resetRegisters()
    guard let priority = low(1), priority <= 0xff, let logical = low(2), let format = low(3),
      let spurious = low(4), spurious & ~0x3ff == 0, let visible = low(5), let pending = low(6),
      (visible | pending) & ~0xef == 0, let timerLvt = low(8), let divide = low(15),
      let initial = low(16), let current = low(17), s.words[19] <= 1, s.words[32] == 0,
      s.words[33] == 0, s.words[34] == 0, s.words[35] == 0,
      // The delivery-status bit of the command register is never set here.
      s.words[7] & (1 << 12) == 0
    else { return false }
    // In x2APIC mode the logical destination is derived and the format
    // register does not exist; in xAPIC mode their unused bits are fixed
    // and the command register's destination is its top byte.
    if next.mode == .x2apic {
      guard logical == (identifier >> 4) << 16 | 1 << (identifier & 15), format == 0xffff_ffff
      else { return false }
    } else {
      guard logical & 0x00ff_ffff == 0, format | 0x0fff_ffff == format,
        s.words[7] & 0x00ff_ffff_0000_0000 == 0
      else { return false }
    }
    next.taskPriority = priority
    next.logicalDestination = logical
    next.destinationFormat = format
    next.spurious = spurious
    next.errorVisible = visible
    next.errorPending = pending
    next.command = s.words[7]
    // A local-vector entry holds exactly the bits `vectorEntry` keeps, and
    // a software-disabled APIC holds every mask set.
    let enabled = next.softwareEnabled
    func entry(_ index: Int, deliveryMode: Bool, pin: Bool) -> UInt32? {
      guard let value = low(index),
        next.vectorEntry(value, deliveryMode: deliveryMode, pin: pin) == value
      else { return nil }
      return value
    }
    guard let machineCheck = entry(9, deliveryMode: true, pin: false),
      let thermal = entry(10, deliveryMode: true, pin: false),
      let performance = entry(11, deliveryMode: true, pin: false),
      let lint0 = entry(12, deliveryMode: true, pin: true),
      let lint1 = entry(13, deliveryMode: true, pin: true),
      let error = entry(14, deliveryMode: false, pin: false),
      enabled || timerLvt & (1 << 16) != 0,
      next.timer.restore(
        lvt: timerLvt, divide: divide, initial: initial, current: current, deadline: s.words[18])
    else { return false }
    next.lvtMachineCheck = machineCheck
    next.lvtThermal = thermal
    next.lvtPerformance = performance
    next.lvtLint0 = lint0
    next.lvtLint1 = lint1
    next.lvtError = error
    // No vector below 16 is ever requested or in service, and a disabled
    // APIC holds nothing.
    guard (s.words[20] | s.words[24]) & 0xffff == 0 else { return false }
    if next.mode == .disabled {
      for index in 1..<32 where index != 3 && index != 4 && !(8...14).contains(index) {
        guard s.words[index] == 0 else { return false }
      }
    }
    next.nmiPending = s.words[19] == 1
    func vectors(_ at: Int) -> VectorSet {
      var set = VectorSet()
      set.a = s.words[at]
      set.b = s.words[at + 1]
      set.c = s.words[at + 2]
      set.d = s.words[at + 3]
      return set
    }
    next.pending = vectors(20)
    next.inService = vectors(24)
    next.triggerMode = vectors(28)
    self = next
    return true
  }
}
