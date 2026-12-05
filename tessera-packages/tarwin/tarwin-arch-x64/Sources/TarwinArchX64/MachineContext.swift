/// Machine-context layout used by the x64 context-switch primitive.
/// The primitive saves the callee-owned integer registers, the interrupted
/// kernel stack and instruction pointers, and the ordinary x87/SSE/AVX state
/// in a fixed XSAVE image.  Tarwin §11.3 makes that ordinary vector state
/// eager.  Machines exposing wider AVX state use the separate complete eager
/// XSAVE switch; only XFD/AMX state remains lazy scheduler state.
public enum X64MachineContextLayout {
  public static let rbx = 0
  public static let rbp = 8
  public static let r12 = 16
  public static let r13 = 24
  public static let r14 = 32
  public static let r15 = 40
  public static let stackPointer = 48
  public static let instructionPointer = 56
  public static let shadowToken = 64
  /// Zero-extended PKRU of the thread while CR4.PKE is active, or zero when
  /// the machine does not expose user protection keys. This is user machine
  /// state and is outside the fixed 1 KiB ordinary XSAVE image.
  public static let pkru = 72
  public static let xsave = 128
  public static let xsaveBytes = 1024
  public static let size = 1152
  public static let alignment = 64

  /// The ordinary x87, SSE and AVX components mandatory in x64.v3.  AMX is
  /// deliberately outside this mask because Tarwin makes it lazy through XFD.
  public static let eagerXSaveMask: UInt64 = 7

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count >= size && address & UInt64(alignment - 1) == 0
  }

  @_semantics("tarwin.context.any")
  public static func validStackTop(_ address: UInt64) -> Bool {
    address != 0 && address & 15 == 0
  }
}

/// Per-CPU control-block offsets consumed by the privileged entry assembly.
/// The block is kernel-private, pinned, 64-byte aligned and addressed by GS
/// base.  The composition publishes every fact before installing the IDT
/// or enabling SYSCALL.
public enum X64PerCPULayout {
  public static let exceptionStackTop = 0
  public static let exceptionNesting = 8
  public static let syscallStackTop = 16
  public static let userStackScratch = 24
  public static let userSS = 32
  public static let userCS = 40
  /// This CPU's `X64EntrySpeculationControl` word (Tarwin section 25.8).
  public static let speculation = 48
  /// Nonzero when the exception exit path owes this CPU's thread a call of
  /// `tarwin_x64_thread_work` (Tarwin sections 8.3 and 12.9).
  public static let threadWork = 56
  /// Top of the kernel stack of the thread this CPU runs.
  public static let threadStackTop = 64
  public static let minimumSize = 72
  public static let alignment = 64

  @_semantics("tarwin.context.any")
  public static func validBlock(address: UInt64, count: Int) -> Bool {
    address != 0 && address & UInt64(alignment - 1) == 0 && count >= minimumSize
  }
}

/// Initialize every assembly-owned word in one validated per-CPU control
/// block before GS base, the IDT or SYSCALL entry is published. The scratch
/// words start at zero because no user frame is active; user CS/SS are the
/// fixed Tarwin segment facts consumed on the syscall return path. The
/// speculation word is the one `x64SpeculationAdmission` resolved for this
/// CPU; there is no default, so a block cannot be published without one. The two
/// stack tops are architecture evidence only here: their backing topology and
/// page-table ownership remain composition obligations.
// Invariant: The guard proved the block holds `X64PerCPULayout.minimumSize /
// 8` words at a non-nil base, and every index written is an `X64PerCPULayout`
// offset below that size. The caller of this `@unsafe` function owns the
// block before it is published in GS base.
@_semantics("tarwin.context.any")
@unsafe public func initializeX64PerCPUControlBlock(
  _ words: UnsafeMutableBufferPointer<UInt64>,
  exceptionStackTop: UInt64, syscallStackTop: UInt64,
  speculation: X64EntrySpeculationControl, la57: Bool = false
) -> Bool {
  guard words.count >= X64PerCPULayout.minimumSize / 8,
    let base = words.baseAddress,
    X64PerCPULayout.validBlock(
      address: UInt64(UInt(bitPattern: base)), count: X64PerCPULayout.minimumSize),
    exceptionStackTop & 15 == 0, syscallStackTop & 15 == 0,
    x64CanonicalKernelAddress(exceptionStackTop, la57: la57),
    x64CanonicalKernelAddress(syscallStackTop, la57: la57)
  else { return false }
  unsafe words[X64PerCPULayout.exceptionStackTop / 8] = exceptionStackTop
  unsafe words[X64PerCPULayout.exceptionNesting / 8] = 0
  unsafe words[X64PerCPULayout.syscallStackTop / 8] = syscallStackTop
  unsafe words[X64PerCPULayout.userStackScratch / 8] = 0
  unsafe words[X64PerCPULayout.userSS / 8] = X64SegmentLayout.userData
  unsafe words[X64PerCPULayout.userCS / 8] = X64SegmentLayout.userCode
  unsafe words[X64PerCPULayout.speculation / 8] = speculation.rawValue
  unsafe words[X64PerCPULayout.threadWork / 8] = 0
  unsafe words[X64PerCPULayout.threadStackTop / 8] = 0
  return true
}

/// Tarwin's x64 GDT layout.  User returns use IRET, so the SYSCALL/SYSRET
/// adjacency rules do not define these values; the composition publishes the
/// same facts in the per-CPU block consumed by the syscall entry.
public enum X64SegmentLayout {
  public static let kernelCode: UInt64 = 0x08
  public static let kernelData: UInt64 = 0x10
  public static let userCode: UInt64 = 0x1b
  public static let userData: UInt64 = 0x23

  @_semantics("tarwin.context.any")
  public static func isUserCodeSegment(_ cs: UInt64) -> Bool {
    cs == userCode || (cs & 0xffff) != kernelCode && cs & 3 == 3
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_context_init")
  @_semantics("tarwin.context.any")
  private func x64ContextInit(
    _ storage: UInt64, _ stackTop: UInt64, _ entry: UInt64, _ argument: UInt64,
    _ shadowToken: UInt64
  ) -> UInt64

  @_extern(c, "tarwin_x64_context_switch")
  @_semantics("tarwin.context.any")
  private func x64ContextSwitch(_ save: UInt64, _ restore: UInt64)

  /// Initialize a first machine context in pinned, private storage.  The
  /// caller owns the 24 KiB kernel stack, its guard and the supervisor shadow
  /// stack beside it. `shadowToken` is the token address prepared for the
  /// thread while CET is active, or zero in the pre-CET boot window. While
  /// active, the two words at that address must already match
  /// `x64InitialSupervisorShadowStack`: restore token first and the
  /// thread-entry return continuation second. Initialization also places the
  /// same continuation at the first word below the ordinary stack top so the
  /// first switch can resume with a CET-enforced RET.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeX64MachineContext(
    storage: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowToken: UInt64
  ) -> Bool {
    X64MachineContextLayout.validStorage(
      address: storage, count: X64MachineContextLayout.size)
      && X64MachineContextLayout.validStackTop(stackTop)
      && x64ContextInit(storage, stackTop, entry, argument, shadowToken) == 1
  }

  /// Switch this CPU between valid pinned machine contexts.  The caller holds
  /// the scheduler's interrupt exclusion and has already accounted for lazy
  /// extended state; the primitive owns the exact eager architectural state.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64MachineContext(save: UInt64, restore: UInt64) {
    x64ContextSwitch(save, restore)
  }
#endif
