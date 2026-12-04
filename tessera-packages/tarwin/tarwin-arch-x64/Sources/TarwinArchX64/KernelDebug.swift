/// Self-hosted debug of the kernel on x64 (Tarwin section 28.5): the four
/// architectural debug-address registers, their DR7 control encoding, the
/// DR6 status evidence and the session register set a debug image replicates
/// to every CPU.
///
/// x64 debug registers have no privilege mask. The session therefore accepts
/// only canonical kernel-half addresses: user code cannot execute or access
/// those addresses, so an enabled register cannot also match user execution
/// at the same linear address. The four address registers are shared by
/// execution breakpoints and data watchpoints, unlike aarch64's separate
/// register banks.

/// Which data accesses a watchpoint reports. x64 has no read-only data
/// breakpoint encoding: RW=01 is write-only and RW=11 is read-or-write. A
/// debugger that is asked for a read-only watchpoint must refuse the packet
/// rather than silently report writes too.
public enum X64WatchedAccess: UInt8, Equatable, Sendable {
  case store = 1
  case any = 3

  @_semantics("tarwin.context.any")
  fileprivate var rwField: UInt64 { rawValue == 1 ? 1 : 3 }
}

/// A hardware execution breakpoint on one kernel instruction. x64
/// instructions have no fixed alignment, so any canonical kernel-half byte
/// address is expressible. The match is exact and is reported before the
/// instruction executes.
public struct X64KernelBreakpoint: Equatable, Sendable {
  public let address: UInt64

  @_semantics("tarwin.context.any")
  public init?(address: UInt64, la57: Bool = false) {
    guard x64CanonicalKernelAddress(address, la57: la57) else { return nil }
    self.address = address
  }

  @_semantics("tarwin.context.any")
  public var valueRegister: UInt64 { address }

  /// This breakpoint's slot-local DR7 fragment: local enable, RW=00
  /// (execution), LEN=00 (the only length encoding legal for execution).
  @_semantics("tarwin.context.any")
  public func controlRegister(slot: Int) -> UInt64 {
    guard slot >= 0, slot < X64KernelDebugSet.registerCount else { return 0 }
    return UInt64(1) << (slot * 2)
  }

  /// Whether an execution at `programCounter` is this breakpoint's match.
  @_semantics("tarwin.context.any")
  public func matches(programCounter: UInt64) -> Bool {
    programCounter == address
  }
}

/// A hardware watchpoint on a naturally aligned 1-, 2-, 4- or 8-byte range
/// of kernel memory. Those are the exact x64 LEN forms; a larger or
/// misaligned range is refused rather than widened, and the debugger splits
/// it over several registers itself.
public struct X64KernelWatchpoint: Equatable, Sendable {
  public let address: UInt64
  public let length: UInt64
  public let access: X64WatchedAccess

  @_semantics("tarwin.context.any")
  public init?(
    address: UInt64, length: UInt64, access: X64WatchedAccess, la57: Bool = false
  ) {
    guard length == 1 || length == 2 || length == 4 || length == 8,
      address & (length - 1) == 0
    else { return nil }
    let (last, overflow) = address.addingReportingOverflow(length - 1)
    guard !overflow, x64CanonicalKernelAddress(address, la57: la57),
      x64CanonicalKernelAddress(last, la57: la57)
    else { return nil }
    self.address = address
    self.length = length
    self.access = access
  }

  @_semantics("tarwin.context.any")
  public var valueRegister: UInt64 { address }

  @_semantics("tarwin.context.any")
  private var lengthField: UInt64 {
    switch length {
    case 1: return 0
    case 2: return 1
    case 4: return 2
    default: return 3
    }
  }

  /// This watchpoint's slot-local DR7 fragment: local enable, its RW access
  /// class and exact LEN encoding in the slot's four control bits.
  @_semantics("tarwin.context.any")
  public func controlRegister(slot: Int) -> UInt64 {
    guard slot >= 0, slot < X64KernelDebugSet.registerCount else { return 0 }
    let shift = slot * 4
    return (UInt64(1) << (slot * 2))
      | (access.rwField << (16 + shift))
      | (lengthField << (18 + shift))
  }

  /// Whether the watched range holds this byte address.
  @_semantics("tarwin.context.any")
  public func covers(_ candidate: UInt64) -> Bool {
    candidate >= address && candidate - address < length
  }

  /// Whether this watchpoint's architectural control reports an access of
  /// `bytes` bytes at `accessAddress` in direction `isStore`. x64 reports a
  /// data breakpoint when any byte of the access overlaps the watched range.
  @_semantics("tarwin.context.any")
  public func matches(accessAddress: UInt64, bytes: UInt64, isStore: Bool) -> Bool {
    guard bytes != 0, accessAddress <= UInt64.max - (bytes - 1) else { return false }
    if access == .store && !isStore { return false }
    let accessEnd = accessAddress + bytes - 1
    let watchedEnd = address + length - 1
    return accessAddress <= watchedEnd && accessEnd >= address
  }
}

/// One bit mask of the four debug-address slots.
public typealias X64DebugSlotMask = UInt8

/// The recognized DR6 status evidence of one kernel #DB, decoded with the
/// DR7 control active for the exception. Simultaneous bits are preserved:
/// a completed step and one or more register matches can be architecturally
/// present together, and collapsing them would lose what the debugger needs
/// to attribute the stop.
public struct X64KernelDebugStatus: Equatable, Sendable {
  /// DR6 exactly as the handler read it.
  public let rawValue: UInt64
  /// Slots whose B0...B3 status bits are set and whose DR7 RW field is
  /// execution (00).
  public let breakpointSlots: X64DebugSlotMask
  /// Slots whose B0...B3 status bits are set and whose DR7 RW field names a
  /// data access (01 or 11). RW=10 is the unsupported I/O encoding and is
  /// reported as unknown rather than either kind.
  public let watchpointSlots: X64DebugSlotMask
  /// DR6.BS: the trap is, at least in part, a completed single-step.
  public let stepping: Bool
  /// DR6.BD: a debug-register access was detected while DR7.GD was set.
  public let generalDetect: Bool
  /// DR6.BT: the legacy task-switch condition. Long mode does not switch
  /// tasks this way, but the architectural bit is kept distinct if read.
  public let taskSwitch: Bool
  /// Status or control evidence outside the architectural cases decoded
  /// here. B0...B3 with RW=10, or no recognized cause at all, makes this true.
  public let unknown: Bool

  @_semantics("tarwin.context.any")
  public init(rawValue dr6: UInt64, control dr7: UInt64) {
    rawValue = dr6
    stepping = dr6 & (1 << 14) != 0
    generalDetect = dr6 & (1 << 13) != 0
    taskSwitch = dr6 & (1 << 15) != 0
    var breakpoints: X64DebugSlotMask = 0
    var watchpoints: X64DebugSlotMask = 0
    var unknown = false
    for slot in 0..<X64KernelDebugSet.registerCount {
      guard dr6 & (UInt64(1) << slot) != 0 else { continue }
      let rw = (dr7 >> (16 + slot * 4)) & 3
      if rw == 0 {
        breakpoints |= UInt8(1 << slot)
      } else if rw == 1 || rw == 3 {
        watchpoints |= UInt8(1 << slot)
      } else {
        unknown = true
      }
    }
    if dr6 & 0xf == 0 && !stepping && !generalDetect && !taskSwitch {
      unknown = true
    }
    breakpointSlots = breakpoints
    watchpointSlots = watchpoints
    self.unknown = unknown
  }

  /// Whether any ordinary kernel-debugger stop cause is present.
  @_semantics("tarwin.context.any")
  public var hasDebuggerEvidence: Bool {
    stepping || breakpointSlots != 0 || watchpointSlots != 0
  }
}

/// A debug exception the kernel took on its own execution.
public enum X64KernelDebugTrap: Equatable, Sendable {
  /// An INT3 instruction. The architectural frame links the byte after it.
  case breakInstruction
  /// A #DB whose DR6/DR7 evidence is decoded without loss.
  case debugException(X64KernelDebugStatus)
}

/// Classify a debug exception taken from the kernel as a kernel-debug trap.
/// Nil for user exceptions and for vectors that are not debug evidence: the
/// ordinary `x64ExceptionDisposition` answer for those stays unchanged, so a
/// release image with no debugger still treats a kernel debug exception as a
/// kernel fault.
@_semantics("tarwin.context.any")
public func x64KernelDebugTrap(
  vector rawVector: UInt64, fromUser: Bool, dr6: UInt64, dr7: UInt64
) -> X64KernelDebugTrap? {
  guard !fromUser, rawVector <= 255 else { return nil }
  let vector = X64ExceptionVector(rawValue: UInt8(rawVector))
  if vector == .breakpoint { return .breakInstruction }
  guard vector == .debug else { return nil }
  return .debugException(X64KernelDebugStatus(rawValue: dr6, control: dr7))
}

/// The execution breakpoints and data watchpoints of one kernel-debug
/// session as x64 register values every CPU programs identically. The four
/// architectural address registers are one shared pool. The debugger edits
/// the set while CPUs are stopped or through the composition's remote-call
/// publication path; each CPU applies the finished register image.
public struct X64KernelDebugSet: Sendable {
  public static let registerCount = 4

  private var values = InlineArray<4, UInt64>(repeating: 0)
  private var controls = InlineArray<4, UInt64>(repeating: 0)
  private var execution = InlineArray<4, Bool>(repeating: false)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Whether any register is programmed.
  @_semantics("tarwin.context.any")
  public var isMatching: Bool {
    for slot in 0..<Self.registerCount where controls[slot] != 0 { return true }
    return false
  }

  /// DR7 exactly as a CPU publishes this set. No global-enable, exact-access
  /// or general-detect bit is set: local enables are sufficient in long mode,
  /// exactness is the architectural behavior of the encodings used here, and
  /// GD would make the debugger's own register maintenance trap.
  @_semantics("tarwin.context.any")
  public var debugControl: UInt64 {
    var control: UInt64 = 0
    for slot in 0..<Self.registerCount { control |= controls[slot] }
    return control
  }

  @_semantics("tarwin.context.any")
  private func freeSlot() -> Int? {
    for slot in 0..<Self.registerCount where controls[slot] == 0 { return slot }
    return nil
  }

  /// Add a breakpoint. Adding one already present succeeds without taking a
  /// second register; false means every debug-address register is in use.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ breakpoint: X64KernelBreakpoint) -> Bool {
    for slot in 0..<Self.registerCount
    where controls[slot] != 0 && execution[slot] && values[slot] == breakpoint.valueRegister {
      return true
    }
    guard let slot = freeSlot() else { return false }
    values[slot] = breakpoint.valueRegister
    controls[slot] = breakpoint.controlRegister(slot: slot)
    execution[slot] = true
    return true
  }

  /// Remove a breakpoint; false when it was not present.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ breakpoint: X64KernelBreakpoint) -> Bool {
    for slot in 0..<Self.registerCount
    where controls[slot] != 0 && execution[slot] && values[slot] == breakpoint.valueRegister {
      values[slot] = 0
      controls[slot] = 0
      execution[slot] = false
      return true
    }
    return false
  }

  /// Add a watchpoint. Adding the same range and access class again succeeds
  /// without taking a second register; false means every debug-address
  /// register is in use.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ watchpoint: X64KernelWatchpoint) -> Bool {
    for slot in 0..<Self.registerCount
    where controls[slot] != 0 && !execution[slot] && values[slot] == watchpoint.valueRegister {
      let existing = X64KernelWatchpoint.debugControlFields(controls[slot], slot: slot)
      let asked = X64KernelWatchpoint.debugControlFields(
        watchpoint.controlRegister(slot: slot), slot: slot)
      if existing == asked { return true }
    }
    guard let slot = freeSlot() else { return false }
    values[slot] = watchpoint.valueRegister
    controls[slot] = watchpoint.controlRegister(slot: slot)
    execution[slot] = false
    return true
  }

  /// Remove a watchpoint; false when that exact range and access class was
  /// not present.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ watchpoint: X64KernelWatchpoint) -> Bool {
    for slot in 0..<Self.registerCount
    where controls[slot] != 0 && !execution[slot] && values[slot] == watchpoint.valueRegister {
      let existing = X64KernelWatchpoint.debugControlFields(controls[slot], slot: slot)
      let asked = X64KernelWatchpoint.debugControlFields(
        watchpoint.controlRegister(slot: slot), slot: slot)
      guard existing == asked else { continue }
      values[slot] = 0
      controls[slot] = 0
      execution[slot] = false
      return true
    }
    return false
  }

  /// The address and DR7 fragment of debug register `slot`; zeros when the
  /// slot is empty or outside the architectural four.
  @_semantics("tarwin.context.any")
  public func registers(_ slot: Int) -> (value: UInt64, control: UInt64) {
    guard slot >= 0, slot < Self.registerCount else { return (0, 0) }
    return (values[slot], controls[slot])
  }
}

extension X64KernelWatchpoint {
  /// Access and length fields of one slot-local control fragment, used to
  /// compare two watches independently of the slot their enable bit sits in.
  @_semantics("tarwin.context.any")
  fileprivate static func debugControlFields(_ control: UInt64, slot: Int) -> UInt64 {
    (control >> (16 + slot * 4)) & 0xf
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_debug_address") private func readDebugAddress(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_debug_address")
  private func writeDebugAddress(_ index: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_dr6") private func readDR6() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_dr6") private func writeDR6(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_dr7") private func readDR7() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_dr7") private func writeDR7(_ value: UInt64)

  /// The executing CPU's architectural debug registers. Every operation acts
  /// on the CPU that calls it; the caller keeps the thread from migrating
  /// meanwhile. The four register indices are always implemented by the x64
  /// architecture, so there is no feature-count discovery to intersect.
  public enum X64KernelDebugUnit {
    /// Bring the CPU's debug state to a known one: every match disabled,
    /// every address zero, and the status evidence clear. Reset leaves the
    /// contents of the debug registers unspecified, so every CPU does this at
    /// bring-up and after resume from a power state that loses them, in every
    /// image. DR7 is cleared first so no partly written pair can match.
    @_semantics("tarwin.context.any")
    public static func reset() {
      writeDR7(0)
      for slot in 0..<X64KernelDebugSet.registerCount {
        writeDebugAddress(UInt64(slot), 0)
      }
      writeDR6(0)
    }

    /// Program this CPU from the session's set. The whole control register
    /// is written last, after every address, so no intermediate pair can
    /// match; single-stepping is not part of this register image because x64
    /// carries it in the stopped frame's RFLAGS.TF rather than in a monitor
    /// control register.
    @_semantics("tarwin.context.any")
    public static func apply(_ set: X64KernelDebugSet) {
      writeDR7(0)
      for slot in 0..<X64KernelDebugSet.registerCount {
        writeDebugAddress(UInt64(slot), set.registers(slot).value)
      }
      writeDR6(0)
      writeDR7(set.debugControl)
    }

    /// DR6/DR7 as the exception path must consume them together.
    @_semantics("tarwin.context.any")
    public static func statusAndControl() -> (status: UInt64, control: UInt64) {
      (readDR6(), readDR7())
    }

    /// Clear DR6 after the handler has copied its evidence. A CPU must not
    /// resume with stale B bits: the next #DB would otherwise be attributed
    /// to matches that did not cause it.
    @_semantics("tarwin.context.any")
    public static func clearStatus() {
      writeDR6(0)
    }

    /// Read back debug address register `slot` and its slot-local fragment
    /// of shared DR7; zeros when the index is outside the architectural four.
    @_semantics("tarwin.context.any")
    public static func registers(_ slot: Int) -> (value: UInt64, control: UInt64) {
      guard slot >= 0, slot < X64KernelDebugSet.registerCount else { return (0, 0) }
      let enableMask = UInt64(3) << (slot * 2)
      let fieldMask = UInt64(0xf) << (16 + slot * 4)
      return (readDebugAddress(UInt64(slot)), readDR7() & (enableMask | fieldMask))
    }
  }
#endif
