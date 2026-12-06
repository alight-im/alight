import KCore

/// The entry-control words as one per-CPU variable (Tarwin §8.4).
///
/// The entry assembly reads and writes these sixteen words at fixed offsets
/// from GS base (`TARWIN_X64_PERCPU_*` in `Entry.S`, mirrored by
/// `X64PerCPULayout`); the stored properties are in that order, so the
/// type's layout is the assembly's. `X64PerCPUSection` declares it through
/// kcore's per-CPU storage type as the first variable of every CPU's block.
public struct X64PerCPUControl {
  /// Top of this CPU's exception stack.
  public var exceptionStackTop: UInt64
  /// Exception frames active on this CPU; owned by the entry assembly.
  public var exceptionNesting: UInt64
  /// The stack a system call enters on: the running thread's kernel stack
  /// once `x64PublishThreadStack` has run.
  public var syscallStackTop: UInt64
  /// The user stack pointer between SYSCALL and the frame; owned by the
  /// entry assembly.
  public var userStackScratch: UInt64
  /// The user stack and code selectors the system-call entry pushes.
  public var userSS: UInt64
  public var userCS: UInt64
  /// This CPU's `X64EntrySpeculationControl` word.
  public var speculation: UInt64
  /// Nonzero while the running thread has work for its own kernel stack.
  public var threadWork: UInt64
  /// Kernel stack top of the thread this CPU runs.
  public var threadStackTop: UInt64
  /// Zero-based logical processor number used to index kernel per-CPU tables.
  /// It is composition identity, not the architectural x2APIC ID.
  public var processor: UInt64
  /// The probe helper-frame slot table publication, or zero/absent before
  /// native probes are armed. These words are architecture-owned publication
  /// state; probe dispatch writes only the table entries they point at.
  public var probeFrameTable: UInt64
  public var probeFrameSlots: UInt64
  /// This CPU's precomputed helper-frame slot address, zero before
  /// publication. It is control evidence, not a frame pointer itself.
  public var probeFrameSlot: UInt64
  /// Reserved cache-line words. They remain zero so a future layout cannot
  /// read stale bytes as evidence.
  public var reserved0: UInt64
  public var reserved1: UInt64
  public var reserved2: UInt64

  @_semantics("tarwin.context.any")
  public init(
    exceptionStackTop: UInt64, syscallStackTop: UInt64,
    speculation: X64EntrySpeculationControl, threadStackTop: UInt64 = 0,
    processor: UInt64
  ) {
    self.exceptionStackTop = exceptionStackTop
    exceptionNesting = 0
    self.syscallStackTop = syscallStackTop
    userStackScratch = 0
    userSS = X64SegmentLayout.userData
    userCS = X64SegmentLayout.userCode
    self.speculation = speculation.rawValue
    threadWork = 0
    self.threadStackTop = threadStackTop
    self.processor = processor
    probeFrameTable = 0
    probeFrameSlots = 0
    probeFrameSlot = 0
    reserved0 = 0
    reserved1 = 0
    reserved2 = 0
  }
}

/// The x64 kernel's per-CPU block (Tarwin §8.4): a kcore per-CPU section
/// whose first variable is the entry assembly's control words, replicated
/// once per CPU and addressed through GS base.
///
/// The composition makes one value, declares every other package's per-CPU
/// variables through `declare` before any block exists, allocates
/// `blockStride` bytes of pinned private kernel memory per CPU, and has each
/// CPU call `initializeBlock` and then `x64InstallPerCPUBase` on its own
/// block before it loads an IDT or enables SYSCALL. A variable is then
/// reached on the running CPU with `x64PerCPUVariable` and on a named CPU
/// with `slot(_:forCPU:firstBlock:)`.
public struct X64PerCPUSection: Sendable {
  /// One cache line: the entry's locked update of the nesting word and the
  /// words beside it never share a line with another CPU's block.
  public static let blockAlignment = X64PerCPULayout.alignment

  public private(set) var layout: PerCPUSectionLayout
  /// The control words, at byte zero of every block.
  public let control: PerCPUVariableOffset<X64PerCPUControl>

  /// Nil only if the control type no longer has the entry assembly's layout.
  @_semantics("tarwin.context.any")
  public init?() {
    var layout = PerCPUSectionLayout()
    guard let control = layout.place(X64PerCPUControl.self),
      control.byteOffset == 0,
      control.byteStride == X64PerCPULayout.minimumSize,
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
  /// published in GS base. Every byte of the block after the control words
  /// is zeroed, so each declared variable starts as all-zero bytes; a
  /// variable whose zero pattern is not a valid value is initialized by its
  /// owner through `slot` before the CPU installs the block.
  // Invariant: The caller of this `@unsafe` function vouches that `base` is
  // `blockStride` bytes of pinned private kernel memory used by nothing
  // else yet. `validBlockBase` checks its alignment, the control words are
  // the layout's first `minimumSize` bytes, and the zeroed words run from
  // there to `blockStride`, a multiple of sixty-four, so every store is
  // inside the block and aligned.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeBlock(
    base: UInt64, control value: X64PerCPUControl, la57: Bool = false
  ) -> Bool {
    guard let stride = blockStride, layout.validBlockBase(base),
      base <= UInt64.max - UInt64(stride),
      value.exceptionStackTop & 15 == 0, value.syscallStackTop & 15 == 0,
      x64CanonicalKernelAddress(value.exceptionStackTop, la57: la57),
      x64CanonicalKernelAddress(value.syscallStackTop, la57: la57),
      value.threadStackTop == 0
        || value.threadStackTop & 15 == 0
          && x64CanonicalKernelAddress(value.threadStackTop, la57: la57),
      X64LogicalProcessor.valid(value.processor),
      value.probeFrameTable == 0, value.probeFrameSlots == 0, value.probeFrameSlot == 0,
      value.reserved0 == 0, value.reserved1 == 0, value.reserved2 == 0,
      let slot = unsafe control.slot(inBlockBase: base, section: layout),
      let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(base))
    else { return false }
    unsafe slot.pointee = value
    var index = X64PerCPULayout.minimumSize / 8
    while index < stride / 8 {
      unsafe words[index] = 0
      index += 1
    }
    return true
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Publish a block `section.initializeBlock` wrote as this CPU's per-CPU
  /// base (Tarwin §8.4: the per-CPU base is GS base).
  @_semantics("tarwin.context.any")
  public func x64InstallPerCPUBase(_ base: UInt64, section: borrowing X64PerCPUSection) -> Bool {
    guard let stride = section.blockStride, section.layout.validBlockBase(base) else {
      return false
    }
    return x64InstallPerCPUBase(base, bytes: stride)
  }

  /// The running CPU's instance of a per-CPU variable declared in `section`.
  // Invariant: GS base holds the base `x64InstallPerCPUBase` accepted, a
  // block `initializeBlock` wrote for `section`, and the variable's offset
  // is checked against that section's layout, so the pointer is inside this
  // CPU's block and aligned; nil before a base is installed. The caller of
  // this `@unsafe` function vouches that the thread cannot move to another
  // CPU while it uses the pointer (it runs in an exception, with interrupts
  // masked or with migration disabled).
  @_semantics("tarwin.context.any")
  @unsafe public func x64PerCPUVariable<Element>(
    _ variable: PerCPUVariableOffset<Element>, in section: borrowing X64PerCPUSection
  ) -> UnsafeMutablePointer<Element>? {
    unsafe variable.slot(inBlockBase: x64PerCPUBase(), section: section.layout)
  }
#endif
