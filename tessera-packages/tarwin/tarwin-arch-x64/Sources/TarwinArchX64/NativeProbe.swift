/// The x64 architecture boundary of native-probe dispatch (Tarwin §27.2).
///
/// The probe package owns helper-frame storage and decides when a hit is
/// current. The architecture port owns the CPU-local answer by which helper
/// entry code finds that frame without knowing the probe package's types or
/// depending upward on it. Boot composition bridges the two exactly once per
/// CPU: it publishes the base and length of the probe dispatcher's contiguous
/// pointer-slot table in this CPU's control block, which also receives the
/// precomputed address of this CPU's slot. `tarwin_probe_current_frame` then
/// reads only that validated control word and the frame word it names. No lock
/// is needed because
/// a CPU writes only its own slot, a hit does not migrate while it runs, and
/// nested interrupt hits save and restore that one slot in execution order.

/// Fixed limits of the architecture/probe composition boundary.
public enum X64NativeProbe {
  /// Tarwin's machine-wide logical-processor ceiling. The slot table is
  /// indexed by the composition's logical processor number, never by the
  /// architectural x2APIC ID, whose bits can be sparse or noncontiguous.
  public static let processorLimit: UInt64 = X64LogicalProcessor.limit
  /// Every table entry is one pointer-sized helper-frame slot.
  public static let frameSlotBytes: UInt64 = 8
}

/// The dispatcher's answer for a trap owned by the hit running on this CPU.
///
/// The probe dispatcher proves ownership from its per-CPU current-image slot;
/// this architecture value carries only the two machine words the x64 frame
/// may install. `programCounter` must already be canonical kernel text for the
/// paging mode, so malformed recovery evidence cannot become a kernel-mode
/// jump while it is being passed through exception dispatch.
public struct X64ProbeTrapRecovery: Equatable, Sendable {
  /// Fixed kernel recovery landing pad, normally `tarwin_probe_trapped`.
  public let programCounter: UInt64
  /// Trampoline state passed in the first argument register.
  public let argument: UInt64

  @_semantics("tarwin.context.any")
  public init?(programCounter: UInt64, argument: UInt64, la57: Bool = false) {
    guard x64CanonicalKernelAddress(programCounter, la57: la57) else { return nil }
    self.programCounter = programCounter
    self.argument = argument
  }
}

/// A validated contiguous helper-frame slot table publication.
///
/// The table itself is pinned kernel memory supplied by the probe dispatcher.
/// This value proves only the architectural facts the port may rely on in an
/// interrupt: canonical kernel-half addresses, pointer alignment, nonzero
/// bounded length, no arithmetic wrap and a logical processor inside the
/// table. It does not prove the memory's lifetime; that remains the boot
/// composition's pinning contract.
public struct X64ProbeFrameTablePublication: Equatable, Sendable {
  /// Logical processor whose slot this CPU reads.
  public let processor: UInt64
  /// Base address of entry zero.
  public let tableBase: UInt64
  /// Number of pointer-sized entries in the table.
  public let slotCount: UInt64
  /// Address of this processor's entry, precomputed with overflow already
  /// excluded.
  public let slotAddress: UInt64
  /// Inclusive last byte of the whole table.
  public let lastByte: UInt64

  /// The range must be canonical in the machine's selected paging mode.
  /// LA57 machines may place pinned kernel storage in the wider five-level
  /// kernel half; composition passes the mode it admitted rather than
  /// pretending every kernel allocation is in the four-level intersection.
  @_semantics("tarwin.context.any")
  public init?(processor: UInt64, tableBase: UInt64, slotCount: UInt64, la57: Bool = false) {
    guard processor < slotCount, slotCount <= X64NativeProbe.processorLimit,
      tableBase != 0, tableBase & 7 == 0
    else { return nil }
    // slotCount is at most 4096, so this multiplication cannot overflow.
    let bytes = slotCount * X64NativeProbe.frameSlotBytes
    guard tableBase <= UInt64.max - (bytes - 1) else { return nil }
    let last = tableBase + (bytes - 1)
    guard x64CanonicalKernelAddress(tableBase, la57: la57),
      x64CanonicalKernelAddress(last, la57: la57)
    else { return nil }
    self.processor = processor
    self.tableBase = tableBase
    self.slotCount = slotCount
    slotAddress = tableBase + processor * X64NativeProbe.frameSlotBytes
    lastByte = last
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The logical processor number this CPU was published as. Composition uses
  /// it for the observer platform's `probeCPU`; it is intentionally separate
  /// from the x2APIC ID because probe tables are dense fixed kernel arrays.
  // Invariant: The caller of this `@unsafe` function vouches that GS base
  // holds this CPU's complete control block and that the thread cannot move
  // to another CPU during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func x64CurrentLogicalProcessor() -> UInt64? {
    guard let word = unsafe perCPUControlWord(X64PerCPULayout.processor) else { return nil }
    let processor = unsafe word.pointee
    return X64LogicalProcessor.valid(processor) ? processor : nil
  }

  /// Publish the probe dispatcher's contiguous helper-frame slot table for
  /// this CPU. `base` is the address of entry zero and `slots` the number of
  /// pointer-sized entries; entry order is logical processor order. Call this
  /// once on each CPU after the dispatcher's pinned storage exists and before
  /// any hook that can enter a native probe is armed. The publication is
  /// CPU-local so an uninitialised or malformed CPU has no frame answer rather
  /// than inheriting another CPU's table.
  ///
  /// Validation is complete before any control word changes. The table shape
  /// is published first and this CPU's precomputed slot address last, so a
  /// concurrent interrupted helper never treats partial evidence as authority;
  /// publication is nonetheless a boot-time operation, not a reconfiguration
  /// protocol for live probes.
  // Invariant: The caller of this `@unsafe` function vouches that GS base
  // holds this CPU's complete control block, that the table is pinned kernel
  // memory of `slots` aligned pointer words which outlives every armed hook,
  // and that no probe hit is running on this CPU while the publication is
  // installed. The offsets are inside `X64PerCPULayout`; the table itself is
  // not dereferenced here.
  @discardableResult
  @_semantics("tarwin.context.any")
  @unsafe public func x64PublishProbeFrameTable(
    base: UInt64, slots: UInt64, la57: Bool = false
  ) -> Bool {
    guard let processorWord = unsafe perCPUControlWord(X64PerCPULayout.processor),
      let tableWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameTable),
      let countWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameSlots),
      let slotWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameSlot),
      let publication = X64ProbeFrameTablePublication(
        processor: unsafe processorWord.pointee, tableBase: base, slotCount: slots, la57: la57)
    else { return false }
    unsafe tableWord.pointee = base
    unsafe countWord.pointee = slots
    unsafe slotWord.pointee = publication.slotAddress
    let publishedBase = unsafe tableWord.pointee
    let publishedCount = unsafe countWord.pointee
    let publishedSlot = unsafe slotWord.pointee
    return publishedBase == base && publishedCount == slots
      && publishedSlot == publication.slotAddress
  }

  /// Withdraw this CPU's helper-frame table before dispatcher storage is
  /// torn down. The precomputed slot is cleared first; afterwards the frame
  /// answer is nil even while the stale shape words are being cleared.
  /// Composition must
  /// already have unpublished and drained every hook that can enter a probe
  /// on this CPU.
  // Invariant: The caller of this `@unsafe` function vouches that GS base
  // holds this CPU's complete control block and no probe hit can begin or
  // remain current here while the table is withdrawn.
  @_semantics("tarwin.context.any")
  @unsafe public func x64UnpublishProbeFrameTable() {
    guard let tableWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameTable),
      let countWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameSlots),
      let slotWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameSlot)
    else { return }
    unsafe slotWord.pointee = 0
    unsafe countWord.pointee = 0
    unsafe tableWord.pointee = 0
  }

  /// The helper-frame pointer current on this CPU, or nil when no hit is
  /// current or the CPU's slot publication was never installed or has been
  /// withdrawn. This is the exact symbol `TarwinProbeEntries`
  /// imports. Its result is intentionally opaque here: the architecture port
  /// must not depend upward on the probe package's frame type.
  ///
  /// The indexed word is read once. Only the running CPU writes its own slot,
  /// either in the hit that is executing or in an outer hit this hit
  /// interrupted, so no cross-CPU lock or retry belongs in the boundary. The
  /// slot address itself was fully validated at publication; like the entry
  /// stack words beside it, this kernel-private control word is not re-audited
  /// on every helper call because probe helpers are hot architectural paths.
  // Invariant: GS base is the CPU-local control block installed by the boot
  // composition. Publication proved the slot address canonical, aligned and
  // inside the pinned table. The boot composition vouches that the table
  // memory is pinned for every armed hook. Reading one aligned pointer word
  // is the only table access.
  @_cdecl("tarwin_probe_current_frame")
  @_semantics("tarwin.context.any")
  public func x64ProbeCurrentFrame() -> UnsafeMutableRawPointer? {
    guard let slotWord = unsafe perCPUControlWord(X64PerCPULayout.probeFrameSlot),
      let slot = UnsafeMutablePointer<UInt64>(bitPattern: UInt(unsafe slotWord.pointee))
    else { return nil }
    let frameWord = unsafe slot.pointee
    return UnsafeMutableRawPointer(bitPattern: UInt(frameWord))
  }
#endif
