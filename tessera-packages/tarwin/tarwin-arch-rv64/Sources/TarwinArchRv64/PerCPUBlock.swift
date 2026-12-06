import KCore

/// The architecture control words as one per-CPU variable (Tarwin §8.4).
///
/// The first twelve words are the trap-entry state the assembly reads and
/// writes at fixed offsets from `tp`; the last four carry dense-processor and
/// native-probe publication evidence at the same fixed architecture offsets
/// (`TARWIN_RV64_PERCPU_*` in `Entry.S`, mirrored by `Rv64PerCPULayout`).
/// The stored properties are in that order, so the type's layout is the
/// assembly's. `RvPerCPUSection` declares it through kcore's per-CPU storage
/// type as the first variable of every hart's block.
public struct RvPerCPUControl {
  /// Top of this hart's exception stack.
  public var exceptionStackTop: UInt64
  /// Trap frames active on this hart; owned by the entry assembly.
  public var exceptionNesting: UInt64
  /// Registers the entry parks before a frame exists; owned by the entry
  /// assembly.
  public var entryT6: UInt64
  public var entrySP: UInt64
  public var userTP: UInt64
  public var entryT4: UInt64
  public var entryT5: UInt64
  public var entryUserSSP: UInt64
  /// Supervisor shadow-stack pointer of the exception stack.
  public var kernelSSP: UInt64
  /// Nonzero while the running thread has work for its own kernel stack.
  public var threadWork: UInt64
  /// Kernel stack top of the thread this hart runs.
  public var threadStackTop: UInt64
  /// This hart's `RvEntrySpeculationControl` word.
  public var speculation: UInt64
  /// Zero-based dense logical processor number assigned by boot composition.
  /// It indexes fixed kernel tables and is not the platform's hart ID.
  public var processor: UInt64
  /// The probe helper-frame slot table publication, or zero/absent before
  /// native probes are armed. These words are architecture-owned publication
  /// state; probe dispatch writes only the table entries they point at.
  public var probeFrameTable: UInt64
  public var probeFrameSlots: UInt64
  /// This hart's precomputed helper-frame slot address, zero before
  /// publication. It is control evidence, not a frame pointer itself.
  public var probeFrameSlot: UInt64

  @_semantics("tarwin.context.any")
  public init(
    exceptionStackTop: UInt64, kernelSSP: UInt64,
    speculation: RvEntrySpeculationControl, threadStackTop: UInt64 = 0,
    processor: UInt64
  ) {
    self.exceptionStackTop = exceptionStackTop
    exceptionNesting = 0
    entryT6 = 0
    entrySP = 0
    userTP = 0
    entryT4 = 0
    entryT5 = 0
    entryUserSSP = 0
    self.kernelSSP = kernelSSP
    threadWork = 0
    self.threadStackTop = threadStackTop
    self.speculation = speculation.rawValue
    self.processor = processor
    probeFrameTable = 0
    probeFrameSlots = 0
    probeFrameSlot = 0
  }
}

/// The rv64 kernel's per-CPU block (Tarwin §8.4): a kcore per-CPU section
/// whose first variable is the entry assembly's control words, replicated
/// once per hart and addressed through `tp` (and `sscratch` while the hart
/// runs user code).
///
/// The composition makes one value, declares every other package's per-CPU
/// variables through `declare` before any block exists, allocates
/// `blockStride` bytes of pinned private kernel memory per hart, and has
/// each hart call `initializeBlock` and then `installRv64PerCPUBase` on its
/// own block before it installs a trap vector. A variable is then reached on
/// the running hart with `rvPerCPUVariable` and on a named hart with
/// `slot(_:forCPU:firstBlock:)`.
public struct RvPerCPUSection: Sendable {
  /// The base the entry assembly and `installRv64PerCPUBase` accept.
  public static let blockAlignment = Rv64PerCPULayout.alignment

  public private(set) var layout: PerCPUSectionLayout
  /// The control words, at byte zero of every block.
  public let control: PerCPUVariableOffset<RvPerCPUControl>

  /// Nil only if the control type no longer has the entry assembly's layout.
  @_semantics("tarwin.context.any")
  public init?() {
    var layout = PerCPUSectionLayout()
    guard let control = layout.place(RvPerCPUControl.self),
      control.byteOffset == 0,
      control.byteStride == Rv64PerCPULayout.minimumSize,
      layout.requireBlockAlignment(Self.blockAlignment)
    else { return nil }
    self.layout = layout
    self.control = control
  }

  /// Declare one more per-CPU variable. Its storage is `Element`'s stride in
  /// every hart's block, after everything declared so far; a variable never
  /// moves once declared.
  @_semantics("tarwin.context.any")
  public mutating func declare<Element>(
    _ type: Element.Type = Element.self
  ) -> PerCPUVariableOffset<Element>? {
    layout.place(type)
  }

  /// Bytes one hart's block occupies, and the distance between blocks laid
  /// out contiguously.
  @_semantics("tarwin.context.any")
  public var blockStride: Int? { layout.blockStride }

  /// The block of logical CPU `cpu` in a contiguous array of blocks.
  @_semantics("tarwin.context.any")
  public func blockBase(forCPU cpu: Int, firstBlock: UInt64) -> UInt64? {
    layout.blockBase(forCPU: cpu, firstBlock: firstBlock)
  }

  /// A named hart's instance of a variable, for code that reaches across
  /// harts (bring-up, accounting, a remote-call sender).
  // Invariant: The address is the block base the layout computed for `cpu`
  // plus an offset the layout was checked to contain; forming the pointer
  // dereferences nothing. The caller of this `@unsafe` function vouches that
  // `firstBlock` is the base of blocks for at least `cpu + 1` harts and owns
  // the exclusion against that hart's own accesses.
  @_semantics("tarwin.context.any")
  @unsafe public func slot<Element>(
    _ variable: PerCPUVariableOffset<Element>, forCPU cpu: Int, firstBlock: UInt64
  ) -> UnsafeMutablePointer<Element>? {
    guard let base = blockBase(forCPU: cpu, firstBlock: firstBlock) else { return nil }
    return unsafe variable.slot(inBlockBase: base, section: layout)
  }

  /// Write a hart's control words into its block before the block is
  /// published in `tp`. Every byte of the block after the control words is
  /// zeroed, so each declared variable starts as all-zero bytes; a variable
  /// whose zero pattern is not a valid value is initialized by its owner
  /// through `slot` before the hart installs the block.
  // Invariant: The caller of this `@unsafe` function vouches that `base` is
  // `blockStride` bytes of pinned private kernel memory used by nothing
  // else yet. `validBlockBase` checks its alignment, the control words are
  // the layout's first `minimumSize` bytes, and the zeroed words run from
  // there to `blockStride`, a multiple of sixteen, so every store is inside
  // the block and aligned.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeBlock(
    base: UInt64, control value: RvPerCPUControl, sv57: Bool = false
  ) -> Bool {
    let stackMask = UInt64(Rv64KernelStack.alignment - 1)
    guard let stride = blockStride, layout.validBlockBase(base),
      base <= UInt64.max - UInt64(stride),
      value.exceptionStackTop & stackMask == 0, value.kernelSSP & 7 == 0,
      rvCanonicalKernelAddress(value.exceptionStackTop, sv57: sv57),
      rvCanonicalKernelAddress(value.kernelSSP, sv57: sv57),
      value.threadStackTop == 0
        || value.threadStackTop & stackMask == 0
          && rvCanonicalKernelAddress(value.threadStackTop, sv57: sv57),
      RvLogicalProcessor.valid(value.processor),
      value.probeFrameTable == 0, value.probeFrameSlots == 0, value.probeFrameSlot == 0,
      let slot = unsafe control.slot(inBlockBase: base, section: layout),
      let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(base))
    else { return false }
    unsafe slot.pointee = value
    var index = Rv64PerCPULayout.minimumSize / 8
    while index < stride / 8 {
      unsafe words[index] = 0
      index += 1
    }
    return true
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The running hart's instance of a per-CPU variable declared in `section`
  /// (Tarwin §8.4: the per-CPU base is `tp` in kernel code).
  // Invariant: `tp` holds the base `installRv64PerCPUBase` accepted, a block
  // `initializeBlock` wrote for `section`, and the variable's offset is
  // checked against that section's layout, so the pointer is inside this
  // hart's block and aligned; nil before a base is installed. The caller of
  // this `@unsafe` function vouches that the thread cannot move to another
  // hart while it uses the pointer (it runs in a trap, with interrupts off
  // or with migration disabled).
  @_semantics("tarwin.context.any")
  @unsafe public func rvPerCPUVariable<Element>(
    _ variable: PerCPUVariableOffset<Element>, in section: borrowing RvPerCPUSection
  ) -> UnsafeMutablePointer<Element>? {
    unsafe variable.slot(inBlockBase: rv64PerCPUBase(), section: section.layout)
  }
#endif
