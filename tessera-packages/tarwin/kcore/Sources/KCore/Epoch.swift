/// Deferred-reclamation epochs over caller-owned per-CPU atomic slots.
///
/// A reader enters the current epoch before looking up shared data and leaves
/// it after the last use. A writer logically unlinks an object in one epoch,
/// records that epoch as the object's retirement epoch, and later advances the
/// domain. The object may be destroyed when every CPU is either inactive or
/// active only in a newer epoch. This type does not allocate, own object
/// storage, queue retirements or invoke destructors; the owning subsystem keeps
/// those lists in its explicit allocation domain.
///
/// Slot zero means inactive. In an active slot bits 54...0 are the epoch,
/// bits 62...55 a nonzero nesting depth, and bit 63 the active bit. Depth 255
/// is a transient unvalidated enrollment; depths 1...254 are established
/// readers. Nested entry on one CPU preserves the outermost (oldest) epoch,
/// which is conservative and exact: readers inside the nest may still use data
/// visible to that outermost reader. Enrollment uses seq-cst compare-exchanges
/// and a seq-cst global reload. That total order closes the race between a
/// reader publishing its slot and a writer scanning the slots: if a scan cannot
/// see the reader's first publication, the reader's reload observes the advanced
/// global epoch and enrollment retries before any protected access is made.
///
/// The transitional depth is part of the correctness protocol, not an optional
/// fast-path detail. An interrupt can arrive after the first compare-exchange
/// publishes a slot but before the publishing `enter` has validated and
/// returned. A nested enter on that same CPU must never mistake that unpublished
/// reservation for an already established outer reader. It therefore helps
/// complete the validation (or moves an obsolete transitional epoch forward)
/// and only increments a depth in the established range.
@safe
public struct KernelEpochDomain: ~Copyable, @unchecked Sendable {
  public static let inactiveSlotValue: UInt64 = 0
  public static let maximumEpoch: UInt64 = (UInt64(1) << 55) - 1
  public static let maximumNestingDepth: UInt8 = 254

  private static let activeBit: UInt64 = UInt64(1) << 63
  private static let depthUnit: UInt64 = UInt64(1) << 55
  private static let depthMask: UInt64 = UInt64(0xff) << 55
  private static let transitionalDepth: UInt8 = 255

  private let slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  private let globalEpoch = KernelAtomicUInt64(0)
  public let cpuCount: Int

  /// Take ownership of already initialized per-CPU slots. The slots must be
  /// pinned, naturally aligned atomic words, one per online CPU, and every CPU
  /// must access only its own slot. They must remain inactive whenever that
  /// CPU is outside an epoch read critical section.
  // Invariant: The caller of this `@unsafe` initializer vouches that `slots`
  // are initialized atomic words pinned for the domain's lifetime; `cpuCount <=
  // slots.count` is checked here.
  @_semantics("tarwin.context.any")
  @unsafe public init?(slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>, cpuCount: Int) {
    guard cpuCount > 0, cpuCount <= slots.count else { return nil }
    unsafe self.slots = unsafe slots
    self.cpuCount = cpuCount
  }

  /// Initialize raw pinned storage as epoch slots. This is a composition-time
  /// helper; the backing storage must be unaliased, zero ownership must already
  /// be established by the caller, and the returned buffer must later be
  /// deinitialized exactly once before the storage is reused.
  // Invariant: The caller of this `@unsafe` function vouches that `storage` is
  // unaliased raw memory; the size and alignment for `cpuCount` slots are
  // checked before any slot is initialized.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeSlots(
    _ storage: UnsafeMutableRawBufferPointer, cpuCount: Int
  ) -> UnsafeMutableBufferPointer<KernelAtomicUInt64>? {
    guard cpuCount > 0, let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(MemoryLayout<UInt64>.alignment - 1) == 0,
      storage.count / MemoryLayout<UInt64>.size >= cpuCount
    else { return nil }
    let slots = unsafe storage.bindMemory(to: KernelAtomicUInt64.self)
    guard let slotBase = slots.baseAddress else { return nil }
    for cpu in 0..<cpuCount {
      unsafe slotBase.advanced(by: cpu).initialize(to: KernelAtomicUInt64(inactiveSlotValue))
    }
    return unsafe UnsafeMutableBufferPointer(start: slotBase, count: cpuCount)
  }

  /// Deinitialize slots previously initialized by `initializeSlots`. All CPUs
  /// must have left the domain and no further reclamation scan may be active.
  // Invariant: The caller of this `@unsafe` function vouches that `slots` came
  // from `initializeSlots` and that no domain still uses them.
  @_semantics("tarwin.context.any")
  @unsafe public static func deinitializeSlots(
    _ slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  ) {
    guard let base = slots.baseAddress else { return }
    unsafe base.deinitialize(count: slots.count)
  }

  // Invariant: `cpu` is checked against `cpuCount`, which the initializer
  // checked against `slots.count`.
  @_semantics("tarwin.context.any")
  private func slot(_ cpu: Int) -> UnsafeMutablePointer<KernelAtomicUInt64>? {
    guard cpu >= 0, cpu < cpuCount, let base = unsafe slots.baseAddress else { return nil }
    return unsafe base.advanced(by: cpu)
  }

  @_semantics("tarwin.context.any")
  private static func encode(epoch: UInt64, depth: UInt8) -> UInt64 {
    activeBit | UInt64(depth) << 55 | epoch
  }

  @_semantics("tarwin.context.any")
  private static func decodeActive(_ state: UInt64) -> (epoch: UInt64, depth: UInt8)? {
    guard state & activeBit != 0 else { return nil }
    let depth = UInt8((state & depthMask) >> 55)
    let epoch = state & maximumEpoch
    guard depth != 0, epoch < maximumEpoch else { return nil }
    return (epoch, depth)
  }

  /// Enter the current epoch on `cpu` and return the protecting epoch number.
  /// A nested enter returns the outermost epoch, so every level of the nest is
  /// retired with the same cpu/epoch pair. Nil means the CPU index is invalid,
  /// the nesting limit was reached, the slot is corrupt or the finite epoch
  /// space is exhausted; callers must treat exhaustion or corruption as a
  /// fatal kernel-composition error rather than recycle epochs underneath a
  /// reader.
  ///
  /// The first enrollment is two-phase because the scanner race is closed only
  /// after the slot publication is ordered before a seq-cst reload of the
  /// global epoch. Depth 255 marks that unvalidated publication. If an
  /// interrupting enter observes it, both executions use the same deterministic
  /// completion rule: refresh an obsolete transitional epoch, validate the
  /// global epoch after observing the slot, then convert depth 255 to one
  /// established reader. Only after that conversion may an enter increment the
  /// nesting count and return.
  // Invariant: `slot(_:)` returns a pointer inside `slots` (CPU index range-
  // checked) or nil. The slots are initialized atomic words pinned for the
  // domain's lifetime per the initializer's contract and are accessed only
  // through atomic operations, so concurrent CPUs may touch them.
  @_semantics("tarwin.context.any")
  public borrowing func enter(cpu: Int) -> UInt64? {
    guard let slot = unsafe slot(cpu) else { return nil }
    while true {
      let state = unsafe slot.pointee.loadSeqCst()

      if state == Self.inactiveSlotValue {
        let currentEpoch = globalEpoch.loadSeqCst()
        guard currentEpoch < Self.maximumEpoch else { return nil }
        let desired = Self.encode(epoch: currentEpoch, depth: Self.transitionalDepth)
        _ = unsafe slot.pointee.compareExchangeSeqCst(expected: state, desired: desired)
        continue
      }

      guard let active = Self.decodeActive(state) else { return nil }

      if active.depth == Self.transitionalDepth {
        let currentEpoch = globalEpoch.loadSeqCst()
        guard currentEpoch < Self.maximumEpoch else { return nil }

        if active.epoch != currentEpoch {
          // No reader has returned through this reservation, so moving its
          // epoch forward cannot abandon protection for a live access.
          let refreshed = Self.encode(epoch: currentEpoch, depth: Self.transitionalDepth)
          _ = unsafe slot.pointee.compareExchangeSeqCst(expected: state, desired: refreshed)
          continue
        }

        // The slot load and this global reload participate in one seq-cst
        // order. If the global epoch still matches, every later scanner either
        // observes this publication or its epoch advance would have been
        // visible here. Conversion publishes that proof to every nested enter.
        let established = Self.encode(epoch: active.epoch, depth: 1)
        if unsafe slot.pointee.compareExchangeSeqCst(expected: state, desired: established)
          .exchanged
        {
          return active.epoch
        }
        continue
      }

      guard active.depth < Self.maximumNestingDepth else { return nil }

      // An established reservation has already closed the scanner race. A
      // genuinely nested reader may therefore inherit the outermost epoch.
      // If the slot changed under an interrupting nested enter/exit, retry the
      // whole compare-exchange rather than assuming a depth that no longer
      // exists.
      if unsafe slot.pointee.compareExchangeSeqCst(
        expected: state, desired: state &+ Self.depthUnit
      ).exchanged {
        return active.epoch
      }
    }
  }

  /// Leave one epoch read critical section. The cpu/epoch pair must match the
  /// live outermost enrollment; mismatch is a caller bug and fails rather than
  /// clearing another reader's protection. Nested exits only decrement the
  /// depth; the outermost exit publishes the inactive slot with seq-cst order.
  // Invariant: `slot(_:)` returns a pointer inside `slots` (CPU index range-
  // checked) or nil. The slots are initialized atomic words pinned for the
  // domain's lifetime per the initializer's contract and are accessed only
  // through atomic operations, so concurrent CPUs may touch them.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func exit(cpu: Int, epoch: UInt64) -> Bool {
    guard epoch < Self.maximumEpoch, let slot = unsafe slot(cpu) else { return false }
    while true {
      let state = unsafe slot.pointee.loadSeqCst()
      guard let active = Self.decodeActive(state), active.epoch == epoch,
        active.depth != Self.transitionalDepth
      else { return false }
      let desired =
        active.depth == 1
        ? Self.inactiveSlotValue
        : state &- Self.depthUnit
      if unsafe slot.pointee.compareExchangeSeqCst(expected: state, desired: desired).exchanged {
        return true
      }
    }
  }

  /// Execute a bounded read critical section. The body runs only after the
  /// seq-cst enrollment has closed the scanner race and before the slot's
  /// nesting depth is released.
  @_semantics("tarwin.context.any")
  public borrowing func withReader<R: ~Copyable>(cpu: Int, _ body: () -> R) -> R? {
    guard let epoch = enter(cpu: cpu) else { return nil }
    defer {
      // The matching enter above proves this exact enrollment is live.
      _ = exit(cpu: cpu, epoch: epoch)
    }
    return body()
  }

  /// Advance the global epoch. Writers call this after the removal batch whose
  /// readers they need to exclude; it is not needed for every object. Multiple
  /// writers may call concurrently. False means the finite epoch space is
  /// exhausted and the kernel composition must not continue recycling memory
  /// through this domain.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func advanceEpoch() -> Bool {
    while true {
      let current = globalEpoch.loadSeqCst()
      guard current < Self.maximumEpoch else { return false }
      if globalEpoch.compareExchangeSeqCst(expected: current, desired: current &+ 1).exchanged {
        return true
      }
    }
  }

  /// The epoch to stamp on an object when it is logically unlinked. The
  /// caller must already have made the object unreachable to new readers.
  @_semantics("tarwin.context.any")
  public borrowing func retirementEpoch() -> UInt64? {
    let epoch = globalEpoch.loadAcquire()
    return epoch < Self.maximumEpoch ? epoch : nil
  }

  /// Whether every possible reader of an object retired in `epoch` has left.
  /// This scan is O(number of online CPUs), exact and allocation-free. It is
  /// deliberately conservative about readers in the retirement epoch even
  /// when they enrolled after unlinking; that costs latency, never safety.
  // Invariant: Visits slots `0..<cpuCount`, which the initializer checked
  // against `slots.count`; they are pinned initialized atomic words read only
  // through atomic loads.
  @_semantics("tarwin.context.any")
  public borrowing func canReclaim(retiredAt epoch: UInt64) -> Bool {
    guard epoch < Self.maximumEpoch, globalEpoch.loadSeqCst() > epoch,
      let base = unsafe slots.baseAddress
    else { return false }
    for cpu in 0..<cpuCount {
      let state = unsafe base.advanced(by: cpu).pointee.loadSeqCst()
      if state == Self.inactiveSlotValue { continue }
      guard let active = Self.decodeActive(state) else { return false }
      if active.epoch <= epoch { return false }
    }
    return true
  }

  /// Diagnostic snapshot used by tests and kernel debug checks. The outer nil
  /// means an invalid CPU or corrupt slot; an inner nil means inactive.
  // Invariant: `slot(_:)` returns a pointer inside `slots` (CPU index range-
  // checked) or nil. The slots are initialized atomic words pinned for the
  // domain's lifetime per the initializer's contract and are accessed only
  // through atomic operations, so concurrent CPUs may touch them.
  @_semantics("tarwin.context.any")
  public borrowing func readerEpoch(cpu: Int) -> UInt64?? {
    guard let slot = unsafe slot(cpu) else { return nil }
    let state = unsafe slot.pointee.loadSeqCst()
    if state == Self.inactiveSlotValue { return .some(nil) }
    guard let active = Self.decodeActive(state) else { return nil }
    return .some(active.epoch)
  }

  /// Diagnostic nesting depth used by tests and kernel debug checks. Zero is
  /// inactive, 255 is a transient unvalidated enrollment, and nil is an
  /// invalid CPU or corrupt slot.
  // Invariant: `slot(_:)` returns a pointer inside `slots` (CPU index range-
  // checked) or nil. The slots are initialized atomic words pinned for the
  // domain's lifetime per the initializer's contract and are accessed only
  // through atomic operations, so concurrent CPUs may touch them.
  @_semantics("tarwin.context.any")
  public borrowing func readerNestingDepth(cpu: Int) -> UInt8? {
    guard let slot = unsafe slot(cpu) else { return nil }
    let state = unsafe slot.pointee.loadSeqCst()
    if state == Self.inactiveSlotValue { return 0 }
    guard let active = Self.decodeActive(state) else { return nil }
    return active.depth
  }
}
