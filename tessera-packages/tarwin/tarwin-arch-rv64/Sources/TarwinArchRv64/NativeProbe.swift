/// The rv64 architecture boundary of native-probe dispatch (Tarwin §27.2).
///
/// The probe package owns helper-frame storage, image ownership and the hit
/// lifecycle. This port owns only the CPU-local architectural facts helper
/// entry code may read without depending upward on that package: a dense
/// logical-processor number and the precomputed address of this hart's frame
/// slot. Boot composition publishes the dispatcher's contiguous pinned table
/// once per hart before any native hook can be armed. A hart writes only its
/// own slot, a hit does not migrate while it runs, and nested interrupt hits
/// save and restore that slot in execution order, so the hot lookup needs no
/// lock or retry loop.

/// Tarwin's machine-wide dense logical-processor facts. Logical numbers are
/// assigned once by boot composition in admission order and index fixed
/// kernel tables; they are deliberately not the platform's architectural
/// hart IDs, which can be sparse or noncontiguous.
public enum RvLogicalProcessor {
  /// Highest logical-processor number plus one.
  public static let limit: UInt64 = 4096

  @_semantics("tarwin.context.any")
  public static func valid(_ number: UInt64) -> Bool { number < limit }
}

/// Fixed limits of the architecture/probe composition boundary.
public enum RvNativeProbe {
  /// The slot table is indexed by logical processor number and every entry
  /// is one pointer-sized helper-frame slot.
  public static let processorLimit: UInt64 = RvLogicalProcessor.limit
  public static let frameSlotBytes: UInt64 = 8
}

/// The dispatcher's answer for a kernel trap owned by the hit running on
/// this hart. The probe dispatcher proves ownership from its per-hart
/// current-image slot; this architecture value carries only the two machine
/// words the frame may install. `programCounter` must already be aligned
/// kernel text in the selected translation mode, so malformed recovery
/// evidence cannot become a kernel-mode jump while passing through dispatch.
public struct RvProbeTrapRecovery: Equatable, Sendable {
  /// Fixed kernel recovery landing pad, normally `tarwin_probe_trapped`.
  public let programCounter: UInt64
  /// Trampoline state passed in a0, the first argument register.
  public let argument: UInt64

  /// Nil for an oddly aligned or non-kernel target. rv64's compressed
  /// instruction model makes two bytes the architectural instruction
  /// alignment. Whether the target is the probe package's landing pad, and
  /// whether it carries the Zicfilp LPAD required by kernel hardening, are
  /// composition proofs this value cannot inspect.
  @_semantics("tarwin.context.any")
  public init?(programCounter: UInt64, argument: UInt64, sv57: Bool = false) {
    guard programCounter & 1 == 0,
      rvCanonicalKernelAddress(programCounter, sv57: sv57)
    else { return nil }
    self.programCounter = programCounter
    self.argument = argument
  }
}

/// A validated contiguous helper-frame slot table publication.
///
/// The table itself is pinned kernel memory supplied by the probe dispatcher.
/// This value proves only the architectural facts the port may rely on in an
/// interrupt: kernel-half addresses for the selected translation mode,
/// pointer alignment, nonzero bounded length, no arithmetic wrap and a
/// logical processor inside the table. It does not prove memory lifetime;
/// that remains the boot composition's pinning contract.
public struct RvProbeFrameTablePublication: Equatable, Sendable {
  /// Logical processor whose slot this hart reads.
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

  @_semantics("tarwin.context.any")
  public init?(processor: UInt64, tableBase: UInt64, slotCount: UInt64, sv57: Bool = false) {
    guard processor < slotCount, slotCount <= RvNativeProbe.processorLimit,
      tableBase != 0, tableBase & 7 == 0
    else { return nil }
    // slotCount is at most the fixed processor ceiling, so this multiplication
    // cannot overflow before the inclusive-end check below.
    let bytes = slotCount * RvNativeProbe.frameSlotBytes
    guard tableBase <= UInt64.max - (bytes - 1) else { return nil }
    let last = tableBase + (bytes - 1)
    guard rvCanonicalKernelAddress(tableBase, sv57: sv57),
      rvCanonicalKernelAddress(last, sv57: sv57)
    else { return nil }
    self.processor = processor
    self.tableBase = tableBase
    self.slotCount = slotCount
    slotAddress = tableBase + processor * RvNativeProbe.frameSlotBytes
    lastByte = last
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The logical processor number this hart was published as. Composition
  /// uses it for the observer platform's `probeCPU`; it is intentionally
  /// separate from the platform hart ID because probe tables are dense fixed
  /// kernel arrays.
  // Invariant: The caller of this `@unsafe` function vouches that tp holds
  // this hart's complete control block and that the thread cannot move to
  // another hart during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func rvCurrentLogicalProcessor() -> UInt64? {
    guard let word = unsafe perCPUControlWord(Rv64PerCPULayout.processor) else { return nil }
    let processor = unsafe word.pointee
    return RvLogicalProcessor.valid(processor) ? processor : nil
  }

  /// Publish the probe dispatcher's contiguous helper-frame slot table for
  /// this hart. `base` is the address of entry zero and `slots` the number of
  /// pointer-sized entries; entry order is logical processor order. Call this
  /// once on each hart after the dispatcher's pinned storage exists and before
  /// any hook that can enter a native probe is armed. The publication is
  /// hart-local so an uninitialized or malformed hart has no frame answer
  /// rather than inheriting another hart's table.
  ///
  /// Validation is complete before any control word changes. The table shape
  /// is published first and this hart's precomputed slot address last, so a
  /// concurrent interrupted helper never treats partial evidence as authority;
  /// publication is nevertheless a boot-time operation, not a reconfiguration
  /// protocol for live probes.
  // Invariant: The caller of this `@unsafe` function vouches that tp holds
  // this hart's complete control block, that the table is pinned kernel
  // memory of `slots` aligned pointer words which outlives every armed hook,
  // and that no probe hit is running on this hart while the publication is
  // installed. The offsets are inside `Rv64PerCPULayout`; the table itself is
  // not dereferenced here.
  @discardableResult
  @_semantics("tarwin.context.any")
  @unsafe public func rvPublishProbeFrameTable(
    base: UInt64, slots: UInt64, sv57: Bool = false
  ) -> Bool {
    guard let processorWord = unsafe perCPUControlWord(Rv64PerCPULayout.processor),
      let tableWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameTable),
      let countWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameSlots),
      let slotWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameSlot),
      let publication = RvProbeFrameTablePublication(
        processor: unsafe processorWord.pointee,
        tableBase: base,
        slotCount: slots,
        sv57: sv57)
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

  /// Withdraw this hart's helper-frame table before dispatcher storage is
  /// torn down. The precomputed slot is cleared first; afterwards the frame
  /// answer is nil even while the stale shape words are being cleared.
  /// Composition must already have unpublished and drained every hook that
  /// can enter a probe on this hart.
  // Invariant: The caller of this `@unsafe` function vouches that tp holds
  // this hart's complete control block and no probe hit can begin or remain
  // current here while the table is withdrawn.
  @_semantics("tarwin.context.any")
  @unsafe public func rvUnpublishProbeFrameTable() {
    guard let tableWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameTable),
      let countWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameSlots),
      let slotWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameSlot)
    else { return }
    unsafe slotWord.pointee = 0
    unsafe countWord.pointee = 0
    unsafe tableWord.pointee = 0
  }

  /// The helper-frame pointer current on this hart, or nil when no hit is
  /// current or the hart's slot publication was never installed or has been
  /// withdrawn. This is the exact symbol `TarwinProbeEntries` imports. Its
  /// result is intentionally opaque here: the architecture port must not
  /// depend upward on the probe package's frame type.
  ///
  /// The indexed word is read once. Only the running hart writes its own
  /// slot, either in the hit that is executing or in an outer hit this hit
  /// interrupted, so no cross-hart lock or retry belongs in the boundary. The
  /// slot address itself was fully validated at publication; like the entry
  /// stack words beside it, this kernel-private control word is not re-audited
  /// on every helper call because probe helpers are hot architectural paths.
  // Invariant: tp is the hart-local control block installed by the boot
  // composition. Publication proved the slot address canonical, aligned and
  // inside the pinned table. The boot composition vouches that the table
  // memory is pinned for every armed hook. Reading one aligned pointer word
  // is the only table access.
  @_cdecl("tarwin_probe_current_frame")
  @_semantics("tarwin.context.any")
  public func rvProbeCurrentFrame() -> UnsafeMutableRawPointer? {
    guard let slotWord = unsafe perCPUControlWord(Rv64PerCPULayout.probeFrameSlot),
      let slot = unsafe UnsafeMutablePointer<UInt64>(
        bitPattern: UInt(unsafe slotWord.pointee))
    else { return nil }
    let frameWord = unsafe slot.pointee
    return UnsafeMutableRawPointer(bitPattern: UInt(frameWord))
  }
#endif
