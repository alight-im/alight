/// Machine-context layout used by the aarch64 context-switch primitive.
/// The primitive saves x19...x30, the interrupted kernel stack pointer,
/// FPCR/FPSR and q0...q31.  Saving every vector register is deliberate:
/// Tarwin §11.3 requires ordinary floating-point/vector state to be eager at
/// every switch, while extended SVE/SME state remains separately lazy.
public enum ArmMachineContextLayout {
  public static let x19 = 0
  public static let x20 = 8
  public static let x21 = 16
  public static let x22 = 24
  public static let x23 = 32
  public static let x24 = 40
  public static let x25 = 48
  public static let x26 = 56
  public static let x27 = 64
  public static let x28 = 72
  public static let x29 = 80
  public static let x30 = 88
  public static let stackPointer = 96
  public static let fpcr = 104
  public static let fpsr = 112
  /// Initial/current GCSPR_EL2. On CPUs without FEAT_GCS this word is inert
  /// to hardware but still carries the thread's nonzero shadow-stack top,
  /// keeping the context layout independent of optional-hardware probing.
  public static let gcsPointer = 120
  public static let vectors = 128
  /// Exact asynchronous tag-fault evidence consumed at the switch boundary,
  /// encoded by `armMTETagFaultSnapshot`. Zero means no pending fault. The
  /// scheduler handles and clears this word before the context is reused as
  /// evidence for another switch.
  public static let memoryTagFaults = 640
  public static let size = 656
  public static let alignment = 16

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count >= size && address & UInt64(alignment - 1) == 0
  }

  @_semantics("tarwin.context.any")
  public static func validStackTop(_ address: UInt64) -> Bool {
    address != 0 && address & 15 == 0
  }
}

/// Architectural vector-table slot.  The assembly passes this exact number
/// to the composition dispatcher; it is not an exception cause classification.
public enum ArmExceptionVectorSlot: UInt8, Equatable, Sendable {
  case currentSP0Sync = 0
  case currentSP0IRQ = 1
  case currentSP0FIQ = 2
  case currentSP0SError = 3
  case currentSPxSync = 4
  case currentSPxIRQ = 5
  case currentSPxFIQ = 6
  case currentSPxSError = 7
  case lowerA64Sync = 8
  case lowerA64IRQ = 9
  case lowerA64FIQ = 10
  case lowerA64SError = 11
  case lowerA32Sync = 12
  case lowerA32IRQ = 13
  case lowerA32FIQ = 14
  case lowerA32SError = 15

  @_semantics("tarwin.context.any")
  public var isLowerEL: Bool { rawValue >= 8 }
  @_semantics("tarwin.context.any")
  public var isInterrupt: Bool { rawValue & 3 == 1 || rawValue & 3 == 2 }
}

/// Expected-fault fixup symbols for the two §10.3 copy primitives.  The
/// composition dispatcher compares ELR with the access symbol exactly; any
/// other synchronous kernel fault remains a panic.  These values are names
/// for the boundary, not host-callable functions.
public enum ArmExpectedCopyFault {
  public enum Direction: UInt8, Equatable, Sendable { case load, store }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_context_init")
  @_semantics("tarwin.context.any")
  private func armContextInit(
    _ storage: UInt64, _ stackTop: UInt64, _ entry: UInt64, _ argument: UInt64,
    _ shadowStackPointer: UInt64
  ) -> UInt64

  @_extern(c, "tarwin_aarch64_context_switch")
  @_semantics("tarwin.context.any")
  private func armContextSwitch(_ save: UInt64, _ restore: UInt64)

  @_extern(c, "tarwin_aarch64_context_switch_gcs")
  @_semantics("tarwin.context.any")
  private func armContextSwitchGCS(_ save: UInt64, _ restore: UInt64)

  @_extern(c, "tarwin_aarch64_install_exception_vectors")
  @_semantics("tarwin.context.any")
  private func armInstallExceptionVectors(_ table: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_eret_frame")
  @_semantics("tarwin.context.any")
  private func armExceptionReturnFrame(_ frame: UInt64, _ kernelStackTop: UInt64)

  /// Initialize a first machine context in pinned, private storage.  The
  /// caller owns the 32 KiB kernel stack and its guard and must serialize
  /// publication of the context to the scheduler.  Entry and argument are
  /// kernel-code facts, never user-supplied pointers. `shadowStackPointer` is
  /// the initial GCSPR_EL2 value for the thread's reserved GCS storage; even
  /// when the machine lacks FEAT_GCS it must be nonzero and 8-byte aligned so
  /// every thread carries the §8.3 shadow-stack fact in the same layout.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeArmMachineContext(
    storage: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64,
    shadowStackPointer: UInt64
  ) -> Bool {
    ArmMachineContextLayout.validStorage(address: storage, count: ArmMachineContextLayout.size)
      && ArmMachineContextLayout.validStackTop(stackTop)
      && shadowStackPointer != 0 && shadowStackPointer & 7 == 0
      && armContextInit(storage, stackTop, entry, argument, shadowStackPointer) == 1
  }

  /// Initialize through stack topology proven against the private kernel
  /// translation root. This is the normal scheduler-facing form: it cannot
  /// accidentally pair an arbitrary aligned number with a context and call it
  /// a §8.3 stack. The raw form above remains for the boot composition's
  /// pre-page-table handoff only.
  // Invariant: Forwards to the raw form, which validates `storage`; the caller
  // of this `@unsafe` function vouches that `storage` is a pinned, unshared
  // machine-context block.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeArmMachineContext(
    storage: UInt64, stack: ArmKernelThreadStack, entry: UInt64, argument: UInt64
  ) -> Bool {
    unsafe initializeArmMachineContext(
      storage: storage, stackTop: stack.stackTop, entry: entry, argument: argument,
      shadowStackPointer: stack.initialShadowPointer)
  }

  /// Switch the current CPU from one valid machine context to another.  The
  /// caller must hold the scheduler's interrupt exclusion for this CPU and
  /// must keep both storage allocations pinned until the switch completes.
  @_semantics("tarwin.context.any")
  @unsafe public func switchArmMachineContext(save: UInt64, restore: UInt64) {
    armContextSwitch(save, restore)
  }

  /// The GCS context-switch form. Select it only after the SMP composition has
  /// proven FEAT_GCS machine-wide and enabled EL2 GCS execution; otherwise the
  /// architected register accesses are undefined. The scheduler must use one
  /// form consistently for every thread on the machine.
  @_semantics("tarwin.context.any")
  @unsafe public func switchArmMachineContextGCS(save: UInt64, restore: UInt64) {
    armContextSwitchGCS(save, restore)
  }

  /// Install the private 2,048-byte vector table.  Interrupts remain masked
  /// across installation until the composition has a dispatcher and per-CPU
  /// exception stack ready.
  @_semantics("tarwin.context.any")
  @unsafe public func installArmExceptionVectors(table: UInt64) -> Bool {
    table & 2047 == 0 && armInstallExceptionVectors(table) == 1
  }

  /// Enter EL0 with a complete validated trap frame.  `frame` is the pinned
  /// private kernel frame produced by `ArmInitialState.writeTrapFrame` or the
  /// exception dispatcher; `kernelStackTop` is the top of the interrupted
  /// thread's guarded 32 KiB kernel stack.  The transition consumes both facts
  /// and never returns to the caller.
  @_semantics("tarwin.context.any")
  @unsafe public func enterArmUserFrame(frame: UInt64, kernelStackTop: UInt64) -> Never {
    precondition(frame != 0 && frame & 15 == 0, "unaligned aarch64 user trap frame")
    precondition(kernelStackTop != 0 && kernelStackTop & 15 == 0, "unaligned aarch64 kernel stack")
    armExceptionReturnFrame(frame, kernelStackTop)
    preconditionFailure("tarwin_aarch64_eret_frame returned")
  }
#endif
