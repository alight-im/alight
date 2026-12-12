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
///
/// A domain formed with participation storage separates admission from scan
/// membership and carries a third withdrawal-in-progress bit. Scan membership
/// is published first when a processor joins and remains set through CPU
/// offline withdrawal until that processor's slot is idle; withdrawal is
/// published before admission closes so scanners keep covering the CPU while
/// scan membership makes its final transition. Reclamation therefore visits
/// exactly the processors that can have protected access rather than every
/// slot in the machine's maximum CPU namespace. The scan/admission split is
/// needed because admission closure and a reader slot are independent
/// atomics: an enrollment that races withdrawal either remains inside scan
/// evidence or observes scan membership gone before returning and withdraws
/// its unreturned reservation.
@safe
public struct KernelEpochDomain: ~Copyable, @unchecked Sendable {
  public static let inactiveSlotValue: UInt64 = 0
  public static let maximumEpoch: UInt64 = (UInt64(1) << 55) - 1
  public static let maximumNestingDepth: UInt8 = 254

  private static let activeBit: UInt64 = UInt64(1) << 63
  private static let depthUnit: UInt64 = UInt64(1) << 55
  private static let depthMask: UInt64 = UInt64(0xff) << 55
  private static let transitionalDepth: UInt8 = 255

  /// Publication evidence for one CPU entering epoch participation.
  public enum CPUPublicationResult: UInt8, Sendable {
    /// The CPU index is outside the domain, the domain has no participation
    /// storage, or the participation bits are in an impossible state.
    case invalid = 0
    /// Scan participation was published before admission, in that order.
    case published = 1
    /// Both scan and admission participation were already published.
    case alreadyPublished = 2
    /// A withdrawal has removed admission but scan participation remains
    /// until the CPU's reader slot is idle. Rejoining before that point would
    /// make the withdrawal's exact ownership ambiguous and is refused.
    case withdrawalInProgress = 3
  }

  /// Publication evidence for starting one CPU's epoch withdrawal.
  public enum CPUWithdrawalStartResult: UInt8, Sendable {
    case invalid = 0
    /// The CPU had neither admission nor scan participation.
    case notParticipating = 1
    /// Admission was removed. Scan participation remains until the CPU is
    /// idle and `finishCPUWithdrawalIfIdle` completes.
    case started = 2
    /// Admission was already absent while scan participation remains.
    case alreadyWithdrawing = 3
  }

  /// Completion evidence for one CPU's epoch withdrawal.
  public enum CPUWithdrawalFinishResult: UInt8, Sendable {
    case invalid = 0
    /// The CPU is not in the admission-closed, scan-participating state.
    case notWithdrawing = 1
    /// The CPU's epoch slot is active or corrupt. Scan participation remains
    /// published, so a reclamation scan cannot miss that CPU.
    case cpuNotIdle = 2
    /// Scan participation was removed; the CPU cannot be entered through the
    /// participating form until a later complete publication.
    case finished = 3
  }

  private let slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  /// Optional triple-width participation bitmap storage. The bitmaps are
  /// scan membership, admission and withdrawal in progress. Scan membership
  /// is set before admission during publication; withdrawal is set before
  /// admission closes and remains set through the final offline transition.
  private let participationWords: UnsafeMutableBufferPointer<KernelAtomicUInt64>?
  private let participationBitmapWords: Int
  private let usesParticipation: Bool
  private let globalEpoch = KernelAtomicUInt64(0)
  public let cpuCount: Int

  /// Take ownership of already initialized per-CPU slots. The slots must be
  /// pinned, naturally aligned atomic words, one per CPU in this contiguous
  /// all-participating form, and every CPU must access only its own slot. They
  /// must remain inactive whenever that CPU is outside an epoch read critical
  /// section. Use the participation-storage form when logical CPU indexes can
  /// be offline or otherwise outside the domain.
  // Invariant: The caller of this `@unsafe` initializer vouches that `slots`
  // are initialized atomic words pinned for the domain's lifetime; `cpuCount <=
  // slots.count` is checked here.
  @_semantics("tarwin.context.any")
  @unsafe public init?(slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>, cpuCount: Int) {
    guard cpuCount > 0, cpuCount <= slots.count else { return nil }
    unsafe self.slots = unsafe slots
    unsafe self.participationWords = nil
    self.participationBitmapWords = 0
    self.usesParticipation = false
    self.cpuCount = cpuCount
  }

  /// Bitmap words in one participation bitmap. CPU identities are bounded by
  /// the machine limit of Tarwin §32 when participation is used, keeping the
  /// bitmap scan bounded at 64 words even for a maximum-size machine.
  @_semantics("tarwin.context.any")
  public static func participationBitmapWordCount(cpuCount: Int) -> Int {
    guard cpuCount > 0, cpuCount <= 4096 else { return 0 }
    return (cpuCount - 1) / 64 + 1
  }

  /// Atomic words needed for one domain's scan, admission and withdrawal
  /// participation bitmaps, or zero when the CPU count is outside the machine
  /// limit.
  @_semantics("tarwin.context.any")
  public static func participationWordCount(cpuCount: Int) -> Int {
    3 * participationBitmapWordCount(cpuCount: cpuCount)
  }

  /// Take ownership of initialized per-CPU slots plus zeroed participation
  /// bitmap storage. The bitmap words use `participationWordCount(cpuCount:)`
  /// words: scan membership first, admission second and withdrawal third. A
  /// CPU starts outside the domain and becomes able to enter only through
  /// `publishCPU(_:)`.
  /// Slots and bitmap words must be pinned for the domain's lifetime.
  ///
  /// Lifecycle transitions for one CPU must be externally serialized by the
  /// composition's processor hotplug/offline control plane. The epoch reader
  /// protocol itself remains lock-free; that serialization only makes the
  /// publication result evidence unambiguous.
  // Invariant: The caller of this `@unsafe` initializer vouches that both
  // storage views are pinned, exclusive, initialized atomic storage for the
  // domain's lifetime. Counts are checked before either view is retained.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    participationWords: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    cpuCount: Int
  ) {
    let bitmapWords = Self.participationBitmapWordCount(cpuCount: cpuCount)
    guard cpuCount > 0, cpuCount <= slots.count,
      bitmapWords != 0, participationWords.count >= 3 * bitmapWords
    else { return nil }
    unsafe self.slots = unsafe slots
    unsafe self.participationWords = unsafe participationWords
    self.participationBitmapWords = bitmapWords
    self.usesParticipation = true
    self.cpuCount = cpuCount
  }

  /// Initialize zeroed participation bitmap storage in raw pinned memory.
  /// The returned words must be deinitialized exactly once after every domain
  /// view over them has ended.
  // Invariant: The caller of this `@unsafe` function vouches that `storage`
  // is unaliased raw memory. Alignment and capacity are checked before any
  // atomic word is initialized, and writes are confined to the returned word
  // count.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeParticipationWords(
    _ storage: UnsafeMutableRawBufferPointer, cpuCount: Int
  ) -> UnsafeMutableBufferPointer<KernelAtomicUInt64>? {
    let count = participationWordCount(cpuCount: cpuCount)
    guard count != 0, let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(MemoryLayout<UInt64>.alignment - 1) == 0,
      storage.count / MemoryLayout<UInt64>.size >= count
    else { return nil }
    let words = unsafe storage.bindMemory(to: KernelAtomicUInt64.self)
    guard let wordBase = words.baseAddress else { return nil }
    for index in 0..<count {
      unsafe wordBase.advanced(by: index).initialize(to: KernelAtomicUInt64(0))
    }
    return unsafe UnsafeMutableBufferPointer(start: wordBase, count: count)
  }

  /// Deinitialize participation words made by `initializeParticipationWords`.
  /// Every processor and every reclamation scan must have stopped using them.
  // Invariant: The caller of this `@unsafe` function vouches that `words`
  // came from `initializeParticipationWords` and no domain still uses them.
  @_semantics("tarwin.context.any")
  @unsafe public static func deinitializeParticipationWords(
    _ words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  ) {
    guard let base = words.baseAddress else { return }
    unsafe base.deinitialize(count: words.count)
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

  /// Mask of valid CPU bits in one participation bitmap word.
  @_semantics("tarwin.context.any")
  private func participationValidMask(wordIndex: Int) -> UInt64 {
    let remainder = cpuCount & 63
    guard remainder != 0, wordIndex == participationBitmapWords - 1 else {
      return UInt64.max
    }
    return (UInt64(1) << UInt64(remainder)) - 1
  }

  // Invariant: `cpu` and the word index derived from it are range-checked
  // before forming the pointer. The initializer proved both participation
  // bitmaps have `participationBitmapWords` initialized words.
  @_semantics("tarwin.context.any")
  private borrowing func participationLocation(
    bitmap: Int, cpu: Int
  ) -> (word: UnsafeMutablePointer<KernelAtomicUInt64>, mask: UInt64)? {
    guard bitmap >= 0, bitmap < 3, cpu >= 0, cpu < cpuCount,
      let words = unsafe participationWords,
      let base = words.baseAddress
    else { return nil }
    let wordIndex = cpu >> 6
    let offset = bitmap * participationBitmapWords + wordIndex
    return (unsafe base.advanced(by: offset), UInt64(1) << UInt64(cpu & 63))
  }

  /// Whether this domain carries explicit CPU participation state. Domains
  /// formed without it retain the original contiguous all-slot scan behavior.
  @_semantics("tarwin.context.any")
  public borrowing func hasCPUParticipation() -> Bool {
    usesParticipation
  }

  /// Whether new outermost epoch readers may currently start on `cpu` in the
  /// participating form. Nested readers of an already active slot do not need
  /// this bit because scan participation still covers them.
  // Invariant: `participationLocation` range-checks the CPU and word before
  // the atomic load.
  @_semantics("tarwin.context.any")
  public borrowing func cpuAdmitsEpochEntries(_ cpu: Int) -> Bool {
    guard let location = unsafe participationLocation(bitmap: 1, cpu: cpu)
    else { return false }
    return unsafe location.word.pointee.loadSeqCst() & location.mask != 0
  }

  /// Whether reclamation scans currently include `cpu`. This bit remains set
  /// while withdrawal waits for the CPU's slot to become idle.
  // Invariant: `participationLocation` range-checks the CPU and word before
  // the atomic load.
  @_semantics("tarwin.context.any")
  public borrowing func cpuIsEpochScanned(_ cpu: Int) -> Bool {
    guard let location = unsafe participationLocation(bitmap: 0, cpu: cpu)
    else { return false }
    return unsafe location.word.pointee.loadSeqCst() & location.mask != 0
  }

  // Invariant: `participationLocation` range-checks the CPU and word before
  // the atomic load.
  @_semantics("tarwin.context.any")
  private borrowing func cpuWithdrawalIsPublished(_ cpu: Int) -> Bool {
    guard let location = unsafe participationLocation(bitmap: 2, cpu: cpu)
    else { return false }
    return unsafe location.word.pointee.loadSeqCst() & location.mask != 0
  }

  /// Publish one CPU into the epoch domain. Scan membership is inserted first
  /// and admission second in the seq-cst order. A scanner whose scan-bit load
  /// precedes the insertion is therefore ordered before the CPU's first slot
  /// publication, while the CPU's own enrollment reload still closes the epoch
  /// race exactly as it does in the contiguous form.
  ///
  /// The composition must publish a CPU before that CPU can reach shared data
  /// protected by this domain. It must also serialize publication and
  /// withdrawal transitions for one CPU through its processor-lifecycle
  /// control plane; concurrent lifecycle result evidence is deliberately not
  /// a second hotplug mutual-exclusion mechanism.
  // Invariant: Both bit transitions are single seq-cst atomic RMWs in the
  // documented scan-then-admission order; the bit indexes are range-checked.
  @_semantics("tarwin.context.any")
  public borrowing func publishCPU(_ cpu: Int) -> CPUPublicationResult {
    guard usesParticipation, cpu >= 0, cpu < cpuCount else { return .invalid }
    let scanned = cpuIsEpochScanned(cpu)
    let admitted = cpuAdmitsEpochEntries(cpu)
    let withdrawing = cpuWithdrawalIsPublished(cpu)
    if withdrawing { return .withdrawalInProgress }
    if scanned, !admitted { return .withdrawalInProgress }
    if scanned, admitted { return .alreadyPublished }
    guard !admitted else { return .invalid }
    guard let scan = unsafe participationLocation(bitmap: 0, cpu: cpu),
      let admission = unsafe participationLocation(bitmap: 1, cpu: cpu)
    else { return .invalid }
    _ = unsafe scan.word.pointee.bitwiseOrSeqCst(scan.mask)
    _ = unsafe admission.word.pointee.bitwiseOrSeqCst(admission.mask)
    return .published
  }

  /// Close new outermost epoch entries on `cpu`. The withdrawal bit is
  /// published before admission closes. Reclamation treats that bit as scan
  /// evidence while the final scan-membership transition is in progress, so
  /// clearing scan membership never creates a transiently invisible reader.
  /// Scan membership itself remains set: an entry that already observed
  /// admission may still be in its finite publication path, and established
  /// readers must remain visible until they leave.
  // Invariant: Withdrawal is set before admission is cleared, both by single
  // seq-cst atomic RMWs after the CPU index is range-checked; scan membership
  // is not changed here.
  @_semantics("tarwin.context.any")
  public borrowing func beginCPUWithdrawal(_ cpu: Int) -> CPUWithdrawalStartResult {
    guard usesParticipation, cpu >= 0, cpu < cpuCount,
      let admission = unsafe participationLocation(bitmap: 1, cpu: cpu),
      let withdrawal = unsafe participationLocation(bitmap: 2, cpu: cpu)
    else { return .invalid }
    let scanned = cpuIsEpochScanned(cpu)
    let admitted = cpuAdmitsEpochEntries(cpu)
    let withdrawing = cpuWithdrawalIsPublished(cpu)
    guard scanned else {
      return admitted || withdrawing ? .invalid : .notParticipating
    }
    if withdrawing { return .alreadyWithdrawing }
    guard admitted else { return .invalid }
    _ = unsafe withdrawal.word.pointee.bitwiseOrSeqCst(withdrawal.mask)
    let wasAdmitted = unsafe admission.word.pointee
      .bitwiseAndSeqCst(~admission.mask).oldValue & admission.mask != 0
    return wasAdmitted ? .started : .alreadyWithdrawing
  }

  /// Remove scan participation for a CPU whose admission is closed once its
  /// epoch slot is inactive. If an entry raced admission closure, one of two
  /// exact outcomes holds: the slot is active here and scan membership remains
  /// published, or the entry observes scan membership absent before returning
  /// and withdraws its unreturned transitional enrollment. No protected access
  /// can therefore exist outside the scan set. The withdrawal bit remains
  /// scan evidence throughout the transient scan-bit transition and is cleared
  /// only after the final idle proof, so a concurrent scanner cannot miss an
  /// active reader even while scan membership itself is being reinstated.
  // Invariant: The slot reads use the same initialized per-CPU atomic as the
  // epoch protocol. Scan membership is cleared only after admission is already
  // clear and the first slot read is inactive; the post-clear reload either
  // proves withdrawal or restores scan membership before reporting a busy CPU.
  // Withdrawal remains set until after the idle proof.
  @_semantics("tarwin.context.any")
  public borrowing func finishCPUWithdrawalIfIdle(_ cpu: Int) -> CPUWithdrawalFinishResult {
    guard usesParticipation, cpu >= 0, cpu < cpuCount,
      let scan = unsafe participationLocation(bitmap: 0, cpu: cpu),
      let withdrawal = unsafe participationLocation(bitmap: 2, cpu: cpu)
    else { return .invalid }
    let withdrawing = unsafe withdrawal.word.pointee.loadSeqCst() & withdrawal.mask != 0
    guard !cpuAdmitsEpochEntries(cpu), cpuIsEpochScanned(cpu), withdrawing else {
      return .notWithdrawing
    }
    guard readerNestingDepth(cpu: cpu) == 0 else { return .cpuNotIdle }
    _ = unsafe scan.word.pointee.bitwiseAndSeqCst(~scan.mask)

    // Clearing scan membership after the idle check is not sufficient by
    // itself: an enrollment can have loaded admission before withdrawal and
    // publish its slot after that check. Re-reading the slot after the scan
    // bit is closed orders the two cases exactly. If this load observes a
    // publication, scan membership is restored and withdrawal waits for the
    // reader. If it does not, any later publication necessarily validates
    // scan membership after the clear, observes it absent and cancels before
    // protected access.
    if readerNestingDepth(cpu: cpu) == 0 {
      _ = unsafe withdrawal.word.pointee.bitwiseAndSeqCst(~withdrawal.mask)
      return .finished
    }
    _ = unsafe scan.word.pointee.bitwiseOrSeqCst(scan.mask)
    return .cpuNotIdle
  }

  // Invariant: `slot` names an initialized per-CPU epoch atomic. Scan
  // membership has already disappeared, so no enrollment using this state can
  // have returned a protected epoch; resetting the unreturned reservation is
  // the fail-closed completion of that proof.
  @_semantics("tarwin.context.any")
  private borrowing func cancelUnvalidatedEnrollment(
    _ slot: UnsafeMutablePointer<KernelAtomicUInt64>
  ) {
    while true {
      let state = unsafe slot.pointee.loadSeqCst()
      if state == Self.inactiveSlotValue { return }
      guard let active = Self.decodeActive(state),
        active.depth == Self.transitionalDepth
      else { return }
      if unsafe slot.pointee.compareExchangeSeqCst(
        expected: state, desired: Self.inactiveSlotValue
      ).exchanged { return }
    }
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
        // In a participating domain admission is the edge that closes new
        // outermost readers for CPU offline. Already active nested readers do
        // not consult it: scan membership remains published until they leave.
        if usesParticipation, !cpuAdmitsEpochEntries(cpu) { return nil }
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

        // CPU withdrawal can otherwise observe the still-inactive slot just
        // before the transitional publication and close scan membership. That
        // close is ordered before withdrawal's final slot reload, while this
        // transitional publication is ordered before the scan-membership
        // validation below. Consequently a withdrawal that finished without
        // seeing the transitional state must already have removed scan
        // membership before this validation. No protected access has occurred
        // yet, so the unreturned reservation is withdrawn rather than becoming
        // invisible to later scans. This check must precede conversion to an
        // established depth: established slots are inherited by nested readers
        // without repeating admission evidence.
        if usesParticipation, !cpuIsEpochScanned(cpu) {
          unsafe cancelUnvalidatedEnrollment(slot)
          return nil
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
  /// Without explicit participation this scan is O(number of contiguous CPU
  /// slots), preserving the original boot-shape behavior. With participation
  /// it visits exactly online CPUs: scan membership is the ordinary online
  /// set, while the withdrawal bit keeps a CPU scanned through the final
  /// offline transition. Offline or never-published CPUs cost no per-slot
  /// read. The scan is exact under the publication and withdrawal protocol
  /// and allocation-free. It is deliberately conservative about readers in
  /// the retirement epoch even when they enrolled after unlinking; that costs
  /// latency, never safety.
  // Invariant: Slot indexes either come from `0..<cpuCount` or from the
  // range-checked scan/withdrawal bitmaps; both are below the initialized
  // slot count. Every slot access is an atomic load.
  @_semantics("tarwin.context.any")
  public borrowing func canReclaim(retiredAt epoch: UInt64) -> Bool {
    guard epoch < Self.maximumEpoch, globalEpoch.loadSeqCst() > epoch,
      let base = unsafe slots.baseAddress
    else { return false }

    if usesParticipation {
      guard let words = unsafe participationWords,
        let participationBase = words.baseAddress
      else { return false }
      var wordIndex = 0
      while wordIndex < participationBitmapWords {
        // For each CPU the scan-bit load is before the withdrawal-bit load in
        // the seq-cst order. Withdrawal is set before scan membership can be
        // cleared and cleared only after the final idle proof. Therefore a
        // clear scan bit either pairs with a visible withdrawal bit or belongs
        // to a completed withdrawal that has already proved no reader can
        // return outside scan membership.
        let scanBits = unsafe participationBase.advanced(by: wordIndex).pointee
          .loadSeqCst()
        let withdrawalIndex = 2 * participationBitmapWords + wordIndex
        let withdrawalBits = unsafe participationBase.advanced(by: withdrawalIndex)
          .pointee.loadSeqCst()
        var candidates = (scanBits | withdrawalBits) & participationValidMask(
          wordIndex: wordIndex)
        while candidates != 0 {
          let bit = candidates.trailingZeroBitCount
          let cpu = (wordIndex << 6) + bit
          candidates &= candidates &- 1
          let state = unsafe base.advanced(by: cpu).pointee.loadSeqCst()
          if state != Self.inactiveSlotValue {
            guard let active = Self.decodeActive(state) else { return false }
            if active.epoch <= epoch { return false }
          }
        }
        wordIndex += 1
      }
      return true
    }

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
