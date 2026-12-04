/// Self-hosted debug of the kernel on aarch64 (Tarwin section 28.5; decision
/// AA-066): the monitor control word, hardware breakpoints and watchpoints
/// that match kernel execution only, the classification of the debug
/// exceptions the kernel takes on itself, and the per-CPU register state.
///
/// The kernel runs at EL2 in the VHE host regime with `HCR_EL2.TGE` set, so
/// EL2 is the debug target exception level: a debug exception from the
/// kernel is taken to the kernel's own vectors, and only while
/// `MDSCR_EL1.KDE` is set and `PSTATE.D` is clear. Exception entry sets
/// `PSTATE.D`, so the handlers themselves are never stepped or matched.

/// The debug resources one CPU implements, from `ID_AA64DFR0_EL1`.
public struct ArmDebugFeatures: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// The `DebugVer` field. Six is Armv8.0 debug; larger values add to it.
  @_semantics("tarwin.context.any")
  public var debugVersion: UInt8 { UInt8(rawValue & 0xf) }

  /// Whether the CPU implements the Armv8.0 debug architecture the kernel's
  /// self-hosted debugger uses. Lower encodings include no debug architecture
  /// and reserved values; neither makes the count fields usable evidence.
  @_semantics("tarwin.context.any")
  public var supportsArmv8Debug: Bool { debugVersion >= 6 }

  /// Implemented breakpoints, two to sixteen when `supportsArmv8Debug` holds.
  @_semantics("tarwin.context.any")
  public var breakpointCount: Int { Int((rawValue >> 12) & 0xf) + 1 }

  /// Implemented watchpoints, two to sixteen when `supportsArmv8Debug` holds.
  @_semantics("tarwin.context.any")
  public var watchpointCount: Int { Int((rawValue >> 20) & 0xf) + 1 }

  /// Breakpoints usable for address matching. The highest-numbered
  /// `CTX_CMPs + 1` breakpoints are context-aware; they also match addresses,
  /// so every implemented breakpoint is usable here.
  @_semantics("tarwin.context.any")
  public var addressBreakpointCount: Int { breakpointCount }
}

/// Machine-wide debug-resource evidence on a heterogeneous aarch64 system.
/// Debug registers and their implementation-defined breakpoint and watchpoint
/// counts are per CPU. A session replicated to every CPU may use only the
/// register indices every CPU implements, so this accumulator intersects the
/// per-CPU counts and admits only CPUs with the Armv8.0 debug architecture.
/// The numeric architecture versions are backward-compatible for the baseline
/// used here; taking their minimum is therefore conservative, never a claim
/// that a later extension exists on an earlier CPU.
public struct ArmDebugProcessorSetFeatures: Sendable {
  public private(set) var cpuCount: UInt32 = 0
  public private(set) var armv8DebugOnEveryCPU = true
  public private(set) var minimumDebugVersion: UInt8 = 0
  public private(set) var minimumBreakpointCount = 0
  public private(set) var minimumWatchpointCount = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU into the machine-wide evidence. CPU identity and
  /// duplicate admission belong to the CPU enumerator; this value folds the
  /// architectural evidence it is given exactly once per call.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: ArmDebugFeatures) {
    if cpuCount == UInt32.max {
      armv8DebugOnEveryCPU = false
      return
    }
    let first = cpuCount == 0
    cpuCount += 1
    armv8DebugOnEveryCPU = armv8DebugOnEveryCPU && cpu.supportsArmv8Debug
    if first {
      minimumDebugVersion = cpu.debugVersion
      minimumBreakpointCount = cpu.breakpointCount
      minimumWatchpointCount = cpu.watchpointCount
    } else {
      minimumDebugVersion = min(minimumDebugVersion, cpu.debugVersion)
      minimumBreakpointCount = min(minimumBreakpointCount, cpu.breakpointCount)
      minimumWatchpointCount = min(minimumWatchpointCount, cpu.watchpointCount)
    }
  }

  /// Whether a kernel-debug session can be replicated to every admitted CPU.
  @_semantics("tarwin.context.any")
  public var supportsKernelDebug: Bool {
    cpuCount != 0 && armv8DebugOnEveryCPU && minimumDebugVersion >= 6
      && minimumBreakpointCount >= 2 && minimumWatchpointCount >= 2
  }

  /// Synthetic feature evidence holding exactly the resources every CPU has.
  /// Pass this, rather than one CPU's local `ID_AA64DFR0_EL1` decode, to
  /// `ArmKernelDebugSet` when the session can run on more than one CPU: slots
  /// outside these counts may not exist on some core. Nil when the machine
  /// cannot support replicated kernel debugging.
  @_semantics("tarwin.context.any")
  public var sessionFeatures: ArmDebugFeatures? {
    guard supportsKernelDebug else { return nil }
    return ArmDebugFeatures(
      rawValue: UInt64(minimumDebugVersion)
        | UInt64(minimumBreakpointCount - 1) << 12
        | UInt64(minimumWatchpointCount - 1) << 20)
  }
}

/// The `MDSCR_EL1` value for one CPU's debug activity.
///
/// `TDCC` is always set: the debug communication channel registers are one
/// set per CPU shared by every exception level, so an EL0 access traps
/// rather than letting two processes exchange data through them.
public struct ArmDebugMonitorControl: Equatable, Sendable {
  /// One kernel instruction is being stepped: `SS`.
  public var stepping: Bool
  /// At least one breakpoint or watchpoint is programmed: `MDE`.
  public var matching: Bool

  @_semantics("tarwin.context.any")
  public init(stepping: Bool, matching: Bool) {
    self.stepping = stepping
    self.matching = matching
  }

  @_semantics("tarwin.context.any")
  public var rawValue: UInt64 {
    var value: UInt64 = 1 << 12
    if stepping { value |= 1 }
    if matching { value |= 1 << 15 }
    // KDE: debug exceptions from the kernel's own exception level.
    if stepping || matching { value |= 1 << 13 }
    return value
  }
}

/// A hardware breakpoint on one kernel instruction.
///
/// The control word selects an unlinked address match (`BT` zero) on the
/// whole A64 instruction (`BAS` all ones) at EL2 only (`HMC` one, `SSC`
/// 0b11, `PMC` zero): user code at the same virtual address in another
/// regime never matches.
public struct ArmKernelBreakpoint: Equatable, Sendable {
  public let address: UInt64

  /// Nil unless the address is that of an A64 instruction.
  @_semantics("tarwin.context.any")
  public init?(address: UInt64) {
    guard address & 3 == 0 else { return nil }
    self.address = address
  }

  @_semantics("tarwin.context.any")
  public var valueRegister: UInt64 { address }

  @_semantics("tarwin.context.any")
  public var controlRegister: UInt64 {
    1 | (0xf << 5) | (1 << 13) | (3 << 14)
  }
}

/// Which accesses a watchpoint reports.
public enum ArmWatchedAccess: UInt8, Equatable, Sendable {
  case load = 1
  case store = 2
  case any = 3
}

/// A hardware watchpoint on a range of kernel memory.
///
/// The architecture watches either selected bytes of one doubleword or a
/// naturally aligned power-of-two block of at least sixteen bytes. A range
/// that is neither is refused rather than widened, so the debugger never
/// sees a report for bytes it did not ask about; it splits such a range
/// over several watchpoints itself.
public struct ArmKernelWatchpoint: Equatable, Sendable {
  public let address: UInt64
  public let length: UInt64
  public let access: ArmWatchedAccess

  @_semantics("tarwin.context.any")
  public init?(address: UInt64, length: UInt64, access: ArmWatchedAccess) {
    guard length != 0 else { return nil }
    let (last, overflow) = address.addingReportingOverflow(length - 1)
    guard !overflow else { return nil }
    if address >> 3 != last >> 3 {
      guard length >= 16, length <= 1 << 31, length & (length - 1) == 0,
        address & (length - 1) == 0
      else { return nil }
    }
    self.address = address
    self.length = length
    self.access = access
  }

  /// Whether the block form (`MASK`) rather than the byte-select form.
  @_semantics("tarwin.context.any")
  private var usesMask: Bool { length > 8 }

  @_semantics("tarwin.context.any")
  public var valueRegister: UInt64 { address & ~7 }

  @_semantics("tarwin.context.any")
  public var controlRegister: UInt64 {
    // E, load/store control, EL2 only (HMC one, SSC 0b11, PAC zero).
    var value: UInt64 = 1 | (UInt64(access.rawValue) << 3) | (1 << 13) | (3 << 14)
    if usesMask {
      value |= 0xff << 5
      value |= UInt64(length.trailingZeroBitCount) << 24
    } else {
      let bytes: UInt64 = ((1 << length) - 1) << (address & 7)
      value |= bytes << 5
    }
    return value
  }

  /// Whether the watched range holds this address.
  @_semantics("tarwin.context.any")
  public func covers(_ candidate: UInt64) -> Bool {
    candidate >= address && candidate - address < length
  }

  /// Whether a watchpoint exception that reported `faultAddress` can be this
  /// watchpoint's. The architecture lets the reported address be any byte
  /// of the access from its lowest address up to the highest watched byte it
  /// touched, and an access is at most the largest block a single
  /// instruction writes; the test is therefore whether the watched range
  /// begins within that distance above the reported address or holds it.
  @_semantics("tarwin.context.any")
  public func mayHaveReported(_ faultAddress: UInt64, accessBytes: UInt64) -> Bool {
    if covers(faultAddress) { return true }
    return faultAddress < address && address - faultAddress < accessBytes
  }
}

/// A debug exception the kernel took on its own execution.
public enum ArmKernelDebugTrap: Equatable, Sendable {
  /// A `BRK` instruction with this immediate; the exception link addresses
  /// the instruction itself.
  case breakInstruction(UInt16)
  /// The stepped instruction completed, or was itself an exception return
  /// or a context synchronization that the step reports afterwards. The
  /// exception link addresses the next instruction.
  case step
  /// A hardware breakpoint matched; the instruction has not executed.
  case breakpoint
  /// A hardware watchpoint matched; the access has not happened. The trap
  /// frame's fault address locates it.
  case watchpoint(isStore: Bool, isCacheMaintenance: Bool)
}

/// Classify a synchronous exception taken from the kernel as a debug trap.
///
/// Nil for every other exception and for every vector slot that did not
/// interrupt the kernel: `armExceptionDisposition` keeps its answer for
/// those. A release image never asks; there a kernel debug exception is the
/// kernel panic that disposition already reports.
@_semantics("tarwin.context.any")
public func armKernelDebugTrap(
  slot: ArmExceptionVectorSlot, syndrome: ArmExceptionSyndrome
) -> ArmKernelDebugTrap? {
  guard slot == .currentSP0Sync || slot == .currentSPxSync else { return nil }
  switch syndrome.exceptionClass {
  case .breakpointInstruction64: return .breakInstruction(syndrome.immediate16)
  case .softwareStepCurrent: return .step
  case .breakpointCurrent: return .breakpoint
  case .watchpointCurrent:
    return .watchpoint(
      isStore: syndrome.rawValue & (1 << 6) != 0,
      isCacheMaintenance: syndrome.rawValue & (1 << 8) != 0)
  default: return nil
  }
}

/// The breakpoints, watchpoints and step request of one kernel debug
/// session, as register values every CPU programs identically.
///
/// On a machine with more than one CPU `features` must be the intersected
/// evidence of `ArmDebugProcessorSetFeatures.sessionFeatures`, never one
/// CPU's local count decode: a register index absent on any core is not a
/// resource a machine-wide session may occupy. The debugger edits one value
/// and each CPU applies it: at bring-up, when the session changes (through a
/// remote call), and again after a resume from a power-down state, which
/// loses the debug registers. The step request is the exception: it belongs
/// to the one CPU that is stepping, so it is an argument of `apply` and not
/// part of the shared value.
public struct ArmKernelDebugSet: Sendable {
  public let features: ArmDebugFeatures
  private var breakpointValues = InlineArray<16, UInt64>(repeating: 0)
  private var breakpointControls = InlineArray<16, UInt64>(repeating: 0)
  private var watchpointValues = InlineArray<16, UInt64>(repeating: 0)
  private var watchpointControls = InlineArray<16, UInt64>(repeating: 0)

  @_semantics("tarwin.context.any")
  public init(features: ArmDebugFeatures) { self.features = features }

  /// Whether any breakpoint or watchpoint is programmed.
  @_semantics("tarwin.context.any")
  public var isMatching: Bool {
    for slot in 0..<16
    where breakpointControls[slot] != 0 || watchpointControls[slot] != 0 {
      return true
    }
    return false
  }

  /// Add a breakpoint. Adding one that is already present succeeds without
  /// taking a second register; false means every breakpoint is in use.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ breakpoint: ArmKernelBreakpoint) -> Bool {
    var free = -1
    for slot in 0..<features.addressBreakpointCount {
      if breakpointControls[slot] == 0 {
        if free < 0 { free = slot }
      } else if breakpointValues[slot] == breakpoint.valueRegister {
        return true
      }
    }
    guard free >= 0 else { return false }
    breakpointValues[free] = breakpoint.valueRegister
    breakpointControls[free] = breakpoint.controlRegister
    return true
  }

  /// Remove a breakpoint; false when it was not present.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ breakpoint: ArmKernelBreakpoint) -> Bool {
    for slot in 0..<features.addressBreakpointCount
    where breakpointControls[slot] != 0 && breakpointValues[slot] == breakpoint.valueRegister {
      breakpointControls[slot] = 0
      breakpointValues[slot] = 0
      return true
    }
    return false
  }

  /// Add a watchpoint. Adding one that is already present succeeds without
  /// taking a second register; false means every watchpoint is in use.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ watchpoint: ArmKernelWatchpoint) -> Bool {
    var free = -1
    for slot in 0..<features.watchpointCount {
      if watchpointControls[slot] == 0 {
        if free < 0 { free = slot }
      } else if watchpointValues[slot] == watchpoint.valueRegister,
        watchpointControls[slot] == watchpoint.controlRegister
      {
        return true
      }
    }
    guard free >= 0 else { return false }
    watchpointValues[free] = watchpoint.valueRegister
    watchpointControls[free] = watchpoint.controlRegister
    return true
  }

  /// Remove a watchpoint; false when it was not present.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ watchpoint: ArmKernelWatchpoint) -> Bool {
    for slot in 0..<features.watchpointCount
    where watchpointValues[slot] == watchpoint.valueRegister
      && watchpointControls[slot] == watchpoint.controlRegister
    {
      watchpointControls[slot] = 0
      watchpointValues[slot] = 0
      return true
    }
    return false
  }

  /// The monitor control word for a CPU applying this set.
  @_semantics("tarwin.context.any")
  public func monitorControl(stepping: Bool) -> ArmDebugMonitorControl {
    ArmDebugMonitorControl(stepping: stepping, matching: isMatching)
  }

  /// The value and control registers of breakpoint `slot`; zeros when the
  /// slot is empty or not implemented.
  @_semantics("tarwin.context.any")
  public func breakpointRegisters(_ slot: Int) -> (value: UInt64, control: UInt64) {
    guard slot >= 0, slot < features.breakpointCount else { return (0, 0) }
    return (breakpointValues[slot], breakpointControls[slot])
  }

  /// The value and control registers of watchpoint `slot`; zeros when the
  /// slot is empty or not implemented.
  @_semantics("tarwin.context.any")
  public func watchpointRegisters(_ slot: Int) -> (value: UInt64, control: UInt64) {
    guard slot >= 0, slot < features.watchpointCount else { return (0, 0) }
    return (watchpointValues[slot], watchpointControls[slot])
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_id_aa64dfr0") private func readIDAA64DFR0() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_mdscr") private func readMDSCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_mdscr") private func writeMDSCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_debug_unlock") private func debugUnlock()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_dbgbvr") private func readDBGBVR(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_dbgbvr")
  private func writeDBGBVR(_ index: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_dbgbcr") private func readDBGBCR(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_dbgbcr")
  private func writeDBGBCR(_ index: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_dbgwvr") private func readDBGWVR(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_dbgwvr")
  private func writeDBGWVR(_ index: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_dbgwcr") private func readDBGWCR(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_dbgwcr")
  private func writeDBGWCR(_ index: UInt64, _ value: UInt64)

  /// The executing CPU's debug registers. Every operation acts on the CPU
  /// that calls it; the caller keeps the thread from migrating meanwhile.
  public enum ArmKernelDebugUnit {
    @_semantics("tarwin.context.any")
    public static func features() -> ArmDebugFeatures {
      ArmDebugFeatures(rawValue: readIDAA64DFR0())
    }

    /// Bring the CPU's debug state to a known one: every breakpoint and
    /// watchpoint disabled, the monitor idle, and the OS lock and OS double
    /// lock clear so that later debug exceptions are generated at all. Reset
    /// leaves the breakpoint and watchpoint registers UNKNOWN and the OS
    /// lock set, so every CPU does this at bring-up and after a resume from
    /// a power-down state, in every image.
    @_semantics("tarwin.context.any")
    public static func reset() {
      let implemented = features()
      writeMDSCR(ArmDebugMonitorControl(stepping: false, matching: false).rawValue)
      for slot in 0..<implemented.breakpointCount {
        writeDBGBCR(UInt64(slot), 0)
        writeDBGBVR(UInt64(slot), 0)
      }
      for slot in 0..<implemented.watchpointCount {
        writeDBGWCR(UInt64(slot), 0)
        writeDBGWVR(UInt64(slot), 0)
      }
      debugUnlock()
    }

    /// Program this CPU from the session's set. `stepping` is whether this
    /// CPU steps one kernel instruction on its next exception return; the
    /// stopped frame's program state carries the matching `SS` bit.
    ///
    /// The monitor is idled first and enabled last, so no partly written
    /// register pair can match.
    @_semantics("tarwin.context.any")
    public static func apply(_ set: ArmKernelDebugSet, stepping: Bool) {
      let implemented = features()
      writeMDSCR(ArmDebugMonitorControl(stepping: false, matching: false).rawValue)
      for slot in 0..<implemented.breakpointCount {
        let registers = set.breakpointRegisters(slot)
        writeDBGBCR(UInt64(slot), 0)
        writeDBGBVR(UInt64(slot), registers.value)
        writeDBGBCR(UInt64(slot), registers.control)
      }
      for slot in 0..<implemented.watchpointCount {
        let registers = set.watchpointRegisters(slot)
        writeDBGWCR(UInt64(slot), 0)
        writeDBGWVR(UInt64(slot), registers.value)
        writeDBGWCR(UInt64(slot), registers.control)
      }
      writeMDSCR(set.monitorControl(stepping: stepping).rawValue)
    }

    /// Change only the step request, leaving the programmed matches alone:
    /// the path between two steps of the same session.
    @_semantics("tarwin.context.any")
    public static func setStepping(_ stepping: Bool) {
      let current = readMDSCR()
      let matching = current & (1 << 15) != 0
      writeMDSCR(ArmDebugMonitorControl(stepping: stepping, matching: matching).rawValue)
    }

    @_semantics("tarwin.context.any")
    public static func monitorControl() -> UInt64 { readMDSCR() }

    /// Read back breakpoint `slot`; zeros when it is not implemented.
    @_semantics("tarwin.context.any")
    public static func breakpointRegisters(_ slot: Int) -> (value: UInt64, control: UInt64) {
      guard slot >= 0, slot < features().breakpointCount else { return (0, 0) }
      return (readDBGBVR(UInt64(slot)), readDBGBCR(UInt64(slot)))
    }

    /// Read back watchpoint `slot`; zeros when it is not implemented.
    @_semantics("tarwin.context.any")
    public static func watchpointRegisters(_ slot: Int) -> (value: UInt64, control: UInt64) {
      guard slot >= 0, slot < features().watchpointCount else { return (0, 0) }
      return (readDBGWVR(UInt64(slot)), readDBGWCR(UInt64(slot)))
    }
  }
#endif
