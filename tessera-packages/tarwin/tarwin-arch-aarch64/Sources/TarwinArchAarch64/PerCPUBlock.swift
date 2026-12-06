import KCore

/// The exception-entry control words as one per-CPU variable (Tarwin §8.4).
///
/// The entry assembly reads and writes these thirteen words at fixed offsets
/// from TPIDR_EL1 (`TARWIN_PERCPU_*` in `TarwinArchAarch64Layout.h`, mirrored
/// by `ArmPerCPUExceptionLayout`); the stored properties are in that order,
/// so the type's layout is the assembly's. `ArmPerCPUSection` declares it
/// through kcore's per-CPU storage type as the first variable of every
/// CPU's block.
public struct ArmPerCPUControl {
  /// Top of this CPU's exception stack.
  public var exceptionStackTop: UInt64
  /// Exception frames active on this CPU; owned by the entry assembly.
  public var exceptionNesting: UInt64
  /// `ArmPerCPUExceptionLayout.userGCSActive` once user GCS execution is on,
  /// `kernelGCSActive` once this CPU's kernel runs on a guarded control
  /// stack, `userPermissionOverlayActive` once machine-wide FEAT_S1POE
  /// evidence permits live user POR_EL0 state and
  /// `userPACKeySeparationActive` once process PAC key separation is live.
  public var userGCS: UInt64
  /// The value `armMTEExceptionControl` computed, zero until MTE is admitted.
  public var memoryTagging: UInt64
  /// This CPU's `ArmEntrySpeculationControl` word.
  public var speculation: UInt64
  /// Nonzero while the running thread has work for its own kernel stack.
  public var threadWork: UInt64
  /// Kernel stack top of the thread this CPU runs.
  public var threadStackTop: UInt64
  /// Pointer of this CPU's exception shadow stack, written with
  /// `kernelGCSActive` by `armEnterKernelShadowStack` and zero before.
  public var exceptionShadowStack: UInt64
  /// The process PAC bank active at the most recent lower-EL return, zero
  /// before the first user thread. The entry assembly owns this word.
  public var activeUserPACKeyBank: UInt64
  /// Zero-based dense logical processor number assigned by boot composition.
  /// It indexes fixed kernel tables and is not the sparse MPIDR affinity
  /// encoding read from hardware.
  public var processor: UInt64
  /// The probe helper-frame slot table publication, or zero/absent before
  /// native probes are armed. These words are architecture-owned publication
  /// state; probe dispatch writes only the table entries they point at.
  public var probeFrameTable: UInt64
  public var probeFrameSlots: UInt64
  /// This CPU's precomputed helper-frame slot address, zero before
  /// publication. It is control evidence, not a frame pointer itself.
  public var probeFrameSlot: UInt64

  @_semantics("tarwin.context.any")
  public init(
    exceptionStackTop: UInt64, speculation: ArmEntrySpeculationControl,
    threadStackTop: UInt64 = 0, processor: UInt64
  ) {
    self.exceptionStackTop = exceptionStackTop
    exceptionNesting = 0
    userGCS = 0
    memoryTagging = 0
    self.speculation = speculation.rawValue
    threadWork = 0
    self.threadStackTop = threadStackTop
    exceptionShadowStack = 0
    activeUserPACKeyBank = 0
    self.processor = processor
    probeFrameTable = 0
    probeFrameSlots = 0
    probeFrameSlot = 0
  }

  /// The optional-state word after user GCS publication, or nil when the
  /// machine evidence or CPU state cannot admit it. Publication preserves
  /// every existing bit: kernel GCS may already be live on this CPU and user
  /// permission-overlay state may already have been published. An active
  /// exception is refused because its frame was captured before the gate and
  /// does not hold resumable GCSPR_EL0 state. Re-publication before the first
  /// exception is idempotent and returns the same word.
  @_semantics("tarwin.context.any")
  public static func userGCSPublicationWord(
    current: UInt64, machineWideFeatures: ArmOptionalProcessorFeatures,
    exceptionNesting: UInt64
  ) -> UInt64? {
    guard machineWideFeatures.contains(.gcs), exceptionNesting == 0 else { return nil }
    return current | ArmPerCPUExceptionLayout.userGCSActive
  }

  /// The optional-state word after user permission-overlay state publication,
  /// or nil when the machine evidence or CPU state cannot admit it. This is
  /// the save/restore gate for user-writable POR_EL0, not permission to use
  /// overlay-indexed translations: TCR2_EL2's POE/E0POE controls remain the
  /// translation configuration's separate policy. Publication preserves every
  /// existing bit and is refused inside an exception because a frame captured
  /// before the gate does not hold resumable POR_EL0 state.
  @_semantics("tarwin.context.any")
  public static func userPermissionOverlayPublicationWord(
    current: UInt64, machineWideFeatures: ArmOptionalProcessorFeatures,
    exceptionNesting: UInt64
  ) -> UInt64? {
    guard machineWideFeatures.contains(.stage1PermissionOverlay), exceptionNesting == 0
    else { return nil }
    return current | ArmPerCPUExceptionLayout.userPermissionOverlayActive
  }

  /// The optional-state word after user PAC key-separation publication, or
  /// nil when the machine or CPU state cannot admit it. Pointer
  /// authentication is mandatory baseline evidence rather than an optional
  /// feature bit, so the composition supplies its supported-machine and
  /// kernel-CFI readback proofs explicitly. Publication preserves every
  /// existing bit and is refused inside an exception because a frame captured
  /// before the gate does not carry a resumable process key-bank binding.
  @_semantics("tarwin.context.any")
  public static func userPACKeySeparationPublicationWord(
    current: UInt64, machineSupported: Bool, kernelControlFlowEnabled: Bool,
    exceptionNesting: UInt64
  ) -> UInt64? {
    guard machineSupported, kernelControlFlowEnabled, exceptionNesting == 0
    else { return nil }
    return current | ArmPerCPUExceptionLayout.userPACKeySeparationActive
  }
}

/// The aarch64 kernel's per-CPU block (Tarwin §8.4): a kcore per-CPU section
/// whose first variable is the entry assembly's control words, replicated
/// once per CPU and addressed through TPIDR_EL1.
///
/// The composition makes one value, declares every other package's per-CPU
/// variables through `declare` before any block exists, allocates
/// `blockStride` bytes of pinned private kernel memory per CPU, and has each
/// CPU call `initializeBlock` and then `armInstallPerCPUBase` on its own
/// block before it installs vectors. A variable is then reached on the
/// running CPU with `armPerCPUVariable` and on a named CPU with
/// `slot(_:forCPU:firstBlock:)`.
public struct ArmPerCPUSection: Sendable {
  /// The entry assembly loads TPIDR_EL1-relative words with the block base
  /// in a register that also seeds stack pointers: sixteen-byte alignment.
  public static let blockAlignment = 16

  public private(set) var layout: PerCPUSectionLayout
  /// The control words, at byte zero of every block.
  public let control: PerCPUVariableOffset<ArmPerCPUControl>

  /// Nil only if the control type no longer has the entry assembly's layout.
  @_semantics("tarwin.context.any")
  public init?() {
    var layout = PerCPUSectionLayout()
    guard let control = layout.place(ArmPerCPUControl.self),
      control.byteOffset == 0,
      control.byteStride == ArmPerCPUExceptionLayout.minimumSize,
      layout.requireBlockAlignment(Self.blockAlignment)
    else { return nil }
    self.layout = layout
    self.control = control
  }

  /// Declare one more per-CPU variable. Its storage is `Element`'s stride in
  /// every CPU's block, after everything declared so far; a variable never
  /// moves once declared.
  @_semantics("tarwin.context.any")
  public mutating func declare<Element>(
    _ type: Element.Type = Element.self
  ) -> PerCPUVariableOffset<Element>? {
    layout.place(type)
  }

  /// Bytes one CPU's block occupies, and the distance between blocks laid
  /// out contiguously.
  @_semantics("tarwin.context.any")
  public var blockStride: Int? { layout.blockStride }

  /// The block of CPU `cpu` in a contiguous array of blocks.
  @_semantics("tarwin.context.any")
  public func blockBase(forCPU cpu: Int, firstBlock: UInt64) -> UInt64? {
    layout.blockBase(forCPU: cpu, firstBlock: firstBlock)
  }

  /// A named CPU's instance of a variable, for code that reaches across
  /// CPUs (bring-up, accounting, a remote-call sender).
  // Invariant: The address is the block base the layout computed for `cpu`
  // plus an offset the layout was checked to contain; forming the pointer
  // dereferences nothing. The caller of this `@unsafe` function vouches that
  // `firstBlock` is the base of blocks for at least `cpu + 1` CPUs and owns
  // the exclusion against that CPU's own accesses.
  @_semantics("tarwin.context.any")
  @unsafe public func slot<Element>(
    _ variable: PerCPUVariableOffset<Element>, forCPU cpu: Int, firstBlock: UInt64
  ) -> UnsafeMutablePointer<Element>? {
    guard let base = blockBase(forCPU: cpu, firstBlock: firstBlock) else { return nil }
    return unsafe variable.slot(inBlockBase: base, section: layout)
  }

  /// Write a CPU's control words into its block before the block is
  /// published in TPIDR_EL1. Every byte of the block after the control
  /// words is zeroed, so each declared variable starts as all-zero bytes;
  /// a variable whose zero pattern is not a valid value is initialized by
  /// its owner through `slot` before the CPU installs the block.
  // Invariant: The caller of this `@unsafe` function vouches that `base` is
  // `blockStride` bytes of pinned private kernel memory used by nothing
  // else yet. `validBlockBase` checks its alignment, the control words are
  // the layout's first `minimumSize` bytes, and the zeroed words run from
  // there to `blockStride`, a multiple of sixteen, so every store is inside
  // the block and aligned.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeBlock(base: UInt64, control value: ArmPerCPUControl) -> Bool {
    guard let stride = blockStride, layout.validBlockBase(base),
      base <= UInt64.max - UInt64(stride),
      value.exceptionStackTop != 0, value.exceptionStackTop & 15 == 0,
      value.threadStackTop & 15 == 0,
      ArmLogicalProcessor.valid(value.processor),
      value.probeFrameTable == 0, value.probeFrameSlots == 0, value.probeFrameSlot == 0,
      let slot = unsafe control.slot(inBlockBase: base, section: layout),
      let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(base))
    else { return false }
    unsafe slot.pointee = value
    var index = ArmPerCPUExceptionLayout.minimumSize / 8
    while index < stride / 8 {
      unsafe words[index] = 0
      index += 1
    }
    return true
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// The running CPU's instance of a per-CPU variable declared in `section`
/// (Tarwin §8.4: the per-CPU base is TPIDR_EL1).
// Invariant: TPIDR_EL1 holds the base `armInstallPerCPUBase` accepted, a
// block `initializeBlock` wrote for `section`, and the variable's offset is
// checked against that section's layout, so the pointer is inside this
// CPU's block and aligned; nil before a base is installed. The caller of
// this `@unsafe` function vouches that the thread cannot move to another
// CPU while it uses the pointer (it runs in an exception, with interrupts
// masked or with migration disabled).
@_semantics("tarwin.context.any")
@unsafe public func armPerCPUVariable<Element>(
  _ variable: PerCPUVariableOffset<Element>, in section: borrowing ArmPerCPUSection
) -> UnsafeMutablePointer<Element>? {
  unsafe variable.slot(inBlockBase: armPerCPUBase(), section: section.layout)
}
#endif
