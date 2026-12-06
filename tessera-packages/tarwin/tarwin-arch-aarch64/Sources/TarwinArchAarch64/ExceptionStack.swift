/// Validated per-CPU exception/interrupt stack and control-block topology.
///
/// Tarwin §8.3 gives per-CPU exception stacks the same 32 KiB size as an
/// aarch64 thread kernel stack. The entry assembly additionally requires a
/// pinned per-CPU control block at TPIDR_EL1 carrying the entry assembly's
/// fixed control words. This value proves both halves of that topology before
/// vector installation; it does not install TPIDR_EL1 or the vector table itself.
public struct ArmPerCPUExceptionStack: Sendable {
  public static let pageBytes: UInt64 = 16384
  public static let stackBytes: UInt64 = 32768

  public let control: Range<UInt64>
  public let controlPhysical: Range<UInt64>
  public let stack: Range<UInt64>
  public let stackPhysical: Range<UInt64>

  @_semantics("tarwin.context.any")
  public var stackTop: UInt64 { stack.upperBound }

  /// `controlVA` is the future TPIDR_EL1 value. It need not fill a page, but
  /// every page it touches must be private writable kernel memory at the
  /// corresponding byte of the contiguous physical control range. The stack
  /// is exactly two contiguous 16 KiB pages with an unmapped guard page below.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing ArmKernelTranslation,
    controlVA: UInt64, controlPA: UInt64, controlBytes: UInt64,
    stackVA: UInt64, stackPA: UInt64
  ) {
    let page = Self.pageBytes
    let kernelBase = armKernelHalfBase(format: tables.format)
    let physicalLimit = tables.format.physicalLimit
    guard controlBytes >= UInt64(ArmPerCPUExceptionLayout.minimumSize),
      controlBytes & 7 == 0,
      controlBytes <= physicalLimit,
      controlVA >= kernelBase,
      controlVA & 15 == 0, controlPA & 15 == 0,
      controlPA != 0, controlPA < physicalLimit,
      controlVA <= UInt64.max - controlBytes,
      controlPA <= physicalLimit - controlBytes,
      // A contiguous physical control range represents the virtual range only
      // when both sides have the same offset inside their 16 KiB pages.
      (controlVA ^ controlPA) & (page - 1) == 0,
      stackVA >= kernelBase + page,
      stackVA <= UInt64.max - Self.stackBytes,
      stackPA != 0, stackPA < physicalLimit,
      stackPA <= physicalLimit - Self.stackBytes,
      (stackVA | stackPA) & (page - 1) == 0
    else { return nil }

    let controlRange = controlVA..<(controlVA + controlBytes)
    let controlPhysical = controlPA..<(controlPA + controlBytes)
    let stackRange = stackVA..<(stackVA + Self.stackBytes)
    let stackPhysical = stackPA..<(stackPA + Self.stackBytes)
    let guardedStackReservation = (stackVA - page)..<stackRange.upperBound

    guard tables.isGuard(stackVA - page),
      tables.mapsPrivateDataPage(stackVA, physical: stackPA),
      tables.mapsPrivateDataPage(stackVA + page, physical: stackPA + page),
      !controlRange.overlaps(guardedStackReservation),
      !controlPhysical.overlaps(stackPhysical)
    else { return nil }

    // Validate only pages touched by the control block. Other bytes in those
    // pages may hold the rest of the architecture-independent per-CPU struct;
    // ownership of the complete pinned block remains with the CPU composition.
    var virtualPage = controlVA & ~(page - 1)
    var physicalPage = controlPA & ~(page - 1)
    let lastByte = controlRange.upperBound - 1
    while virtualPage <= lastByte {
      guard tables.mapsPrivateDataPage(virtualPage, physical: physicalPage),
        virtualPage <= UInt64.max - page,
        physicalPage <= physicalLimit - page
      else { return nil }
      virtualPage += page
      physicalPage += page
    }

    control = controlRange
    self.controlPhysical = controlPhysical
    stack = stackRange
    self.stackPhysical = stackPhysical
  }

  /// Initialize the assembly-owned control words in pinned memory for this
  /// CPU. The caller must pass storage for the control block validated above,
  /// perform this before vector installation, and publish TPIDR_EL1 only
  /// after every word is visible. Offset eight is zero because no
  /// exception frame is active; offset sixteen is zero until FEAT_GCS has
  /// been proven machine-wide and user GCS execution has been enabled; offset
  /// twenty-four is zero until machine-wide MTE admission and its exact kernel
  /// checking mode have been programmed. Offset thirty-two is this CPU's
  /// §25.8 entry mitigation: it has no default, because a zero word means
  /// "this CPU model needs none", which only the mitigation table may assert.
  /// Offset sixty-four is zero until a validated frame return publishes the
  /// active process PAC bank.
  // Invariant: `words.count` is checked first against the layout's minimum size
  // in words, and every offset written is a field of that layout, so each index
  // is inside the buffer; the caller of this `@unsafe` function vouches that
  // the block is this CPU's and not yet published.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeControlWords(
    _ words: UnsafeMutableBufferPointer<UInt64>,
    speculation: ArmEntrySpeculationControl,
    processor: UInt64
  ) -> Bool {
    guard words.count >= ArmPerCPUExceptionLayout.minimumSize / 8,
      ArmLogicalProcessor.valid(processor),
      let base = words.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return false }
    unsafe words[ArmPerCPUExceptionLayout.exceptionStackTop / 8] = stackTop
    unsafe words[ArmPerCPUExceptionLayout.exceptionNesting / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.userGCS / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.memoryTagging / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.speculation / 8] = speculation.rawValue
    unsafe words[ArmPerCPUExceptionLayout.threadWork / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.threadStackTop / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.exceptionShadowStack / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.activeUserPACKeyBank / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.processor / 8] = processor
    unsafe words[ArmPerCPUExceptionLayout.probeFrameTable / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.probeFrameSlots / 8] = 0
    unsafe words[ArmPerCPUExceptionLayout.probeFrameSlot / 8] = 0
    return true
  }

  /// Publish the exact MTE exception-control byte set computed by
  /// `armMTEExceptionControl`. This word is local CPU control state, not a
  /// feature proof: composition may set bit zero only after machine-wide MTE
  /// admission, tagged MAIR/TCR state and synchronous kernel checking are all
  /// programmed, and may set bit one only when asynchronous user modes can run.
  // Invariant: `words.count >= 4` is checked first and the memory-tagging word
  // is word 3 of the layout; the caller of this `@unsafe` function vouches that
  // the block is the current CPU's.
  @_semantics("tarwin.context.any")
  @unsafe public func writeMemoryTaggingControl(
    _ words: UnsafeMutableBufferPointer<UInt64>, value: UInt64
  ) -> Bool {
    guard words.count >= 4, armMTEExceptionControlValid(value) else { return false }
    unsafe words[ArmPerCPUExceptionLayout.memoryTagging / 8] = value
    return true
  }
}
