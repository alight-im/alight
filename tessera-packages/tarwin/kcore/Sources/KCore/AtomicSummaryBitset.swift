/// A processor-shared bitmap with a scalable atomic selection index.
///
/// `KernelAtomicBitset` makes individual bit mutations atomic but its scans
/// are linear in the bitmap width. `KernelAtomicSummaryBitset` adds two
/// caller-pinned summary trees: one tracks words containing a set bit and one
/// tracks words containing a clear bit. A first-set, first-clear or claim scan
/// descends one tree and then examines at most one fixed group of eight
/// leaf words, so its cost is logarithmic in the bitmap width rather than
/// linear.
///
/// The leaf word is the authoritative atomic state. Summary lanes are
/// repaired by the mutating operation before that operation returns; a scan
/// always validates its selected leaf word atomically. While a mutation is
/// still running a scan may observe a stale positive summary lane, backtrack
/// and inspect another lane. Once no mutation is in flight the summary is
/// exact. This weakly consistent concurrent-scan contract is intentional: it
/// keeps bit mutation lock-free (compare-exchange lane repair can retry under
/// contention, but some processor's repair then progresses) without requiring
/// a multiword atomic snapshot.
///
/// Both bitmap and summary storage are pinned and initialized by the caller.
/// The bitset never allocates, releases storage or copies itself. Public bit
/// mutations name the same relaxed/acquire/release/acq_rel/seq-cst orderings
/// as the flat atomic bitset; summary repair is deliberately seq-cst so the
/// index's internal ordering does not depend on the caller's payload edge.
/// Every processor must stop using the view before the caller deinitializes
/// those words.
@safe
public struct KernelAtomicSummaryBitset: ~Copyable, @unchecked Sendable {
  /// Leaf bitmap words. Bit order inside each word is little-endian.
  private let words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  /// Two concatenated counter trees: first set-present, then clear-present.
  private let summary: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  /// Number of addressable bits; spare bits in the final leaf word do not
  /// exist from the bitmap's point of view.
  public let bitCount: Int
  private let leafWordCount: Int
  private let leafGroupCount: Int
  private let treeWordCount: Int
  private let levelCount: Int

  /// Leaf words summarized by one bottom counter. Eight keeps validation of
  /// a selected group short while an eight-bit lane still counts every leaf
  /// word in the group exactly.
  @_semantics("tarwin.context.any")
  private static var leafWordsPerGroup: Int { 8 }

  /// Ordering cases shared by the small internal dispatch helpers. Ordering
  /// remains static at each public entry point; the enum only avoids five
  /// copies of the summary-repair state machine.
  private enum Ordering {
    case relaxed
    case acquire
    case release
    case acqRel
    case seqCst
  }

  /// Number of leaf bitmap words required for `bitCount` addressable bits.
  @_semantics("tarwin.context.any")
  public static func wordCount(forBitCount bitCount: Int) -> Int {
    guard bitCount > 0 else { return 0 }
    return (bitCount - 1) / 64 + 1
  }

  /// Number of atomic summary words required for both selection trees.
  ///
  /// The layout is fixed for a leaf width. Level zero packs eight 8-bit
  /// counters in each word, one counter per group of up to eight leaf words.
  /// Each higher counter records how many counters in one child summary word
  /// are nonzero. This keeps summary storage at a small fixed fraction of the
  /// leaf bitmap while making each descent step a constant-time byte scan.
  @_semantics("tarwin.context.any")
  public static func summaryWordCount(forLeafWordCount leafWordCount: Int) -> Int {
    guard leafWordCount > 0 else { return 0 }
    var width = bottomWidth(forLeafWordCount: leafWordCount)
    var words = 0
    while true {
      words += width
      if width == 1 { break }
      width = roundedUp(width, by: 8)
    }
    return words * 2
  }

  /// Initialize zeroed leaf words in caller-pinned raw storage.
  ///
  /// The storage must be aligned for `UInt64` and large enough for
  /// `wordCount(forBitCount:)` words. It remains owned by the caller; copy
  /// the returned buffer nowhere except into formation of the bitset view.
  // Invariant: this writes every word before publication, so no atomic cell
  // is observed before initialization.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeWords(
    _ storage: UnsafeMutableRawBufferPointer, bitCount: Int
  ) -> UnsafeMutableBufferPointer<KernelAtomicUInt64>? {
    let count = wordCount(forBitCount: bitCount)
    guard count != 0, let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(MemoryLayout<UInt64>.alignment - 1) == 0,
      storage.count / MemoryLayout<UInt64>.size >= count
    else { return nil }
    let bound = unsafe storage.bindMemory(to: KernelAtomicUInt64.self)
    guard let wordBase = bound.baseAddress else { return nil }
    for index in 0..<count {
      unsafe wordBase.advanced(by: index).initialize(to: KernelAtomicUInt64(0))
    }
    return unsafe UnsafeMutableBufferPointer(start: wordBase, count: count)
  }

  /// Initialize summary words for an empty bitmap in caller-pinned raw
  /// storage. The set-present tree is zero and the clear-present tree is
  /// populated with every valid leaf word's initial not-full state.
  // Invariant: this writes every word before publication, so no atomic cell
  // is observed before initialization.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeSummaryWords(
    _ storage: UnsafeMutableRawBufferPointer, leafWordCount: Int
  ) -> UnsafeMutableBufferPointer<KernelAtomicUInt64>? {
    let count = summaryWordCount(forLeafWordCount: leafWordCount)
    guard count != 0, let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(MemoryLayout<UInt64>.alignment - 1) == 0,
      storage.count / MemoryLayout<UInt64>.size >= count
    else { return nil }
    let bound = unsafe storage.bindMemory(to: KernelAtomicUInt64.self)
    guard let wordBase = bound.baseAddress else { return nil }
    for index in 0..<count {
      unsafe wordBase.advanced(by: index).initialize(to: KernelAtomicUInt64(0))
    }
    unsafe seedEmptyClearTree(wordBase, leafWordCount: leafWordCount)
    return unsafe UnsafeMutableBufferPointer(start: wordBase, count: count)
  }

  /// Populate the clear-present tree for an empty leaf bitmap. Every valid
  /// leaf word is initially not full, so bottom lanes count the real leaf
  /// words in their fixed eight-word groups and upper lanes count nonzero
  /// child lanes. The set-present tree remains zero.
  // Invariant: this runs inside `initializeSummaryWords` before publication,
  // so the atomic words are initialized but no processor can race the lane
  // read-modify-writes; all indexes come from the same fixed layout that
  // sized the buffer.
  @_semantics("tarwin.context.any")
  private static func seedEmptyClearTree(
    _ wordBase: UnsafeMutablePointer<KernelAtomicUInt64>, leafWordCount: Int
  ) {
    let treeWords = summaryWordCount(forLeafWordCount: leafWordCount) / 2
    let clearBase = treeWords
    let groups = roundedUp(leafWordCount, by: leafWordsPerGroup)
    for group in 0..<groups {
      let firstWord = group * leafWordsPerGroup
      let count = UInt64(min(leafWordsPerGroup, leafWordCount - firstWord))
      unsafe writeInitialSummaryLane(
        wordBase, treeBase: clearBase, leafWordCount: leafWordCount, level: 0,
        laneIndex: group, value: count)
    }

    let levels = levelCount(forLeafWordCount: leafWordCount)
    var level = 1
    while level < levels {
      let childWidth = levelWidth(forLeafWordCount: leafWordCount, level: level - 1)
      for childWordIndex in 0..<childWidth {
        let child = unsafe wordBase.advanced(
          by: clearBase + levelOffset(forLeafWordCount: leafWordCount, level: level - 1)
            + childWordIndex)
        let word = unsafe child.pointee.loadSeqCst()
        var nonzero = UInt64(0)
        for lane in 0..<8 {
          if (word >> UInt64(lane * 8)) & 0xff != 0 { nonzero += 1 }
        }
        unsafe writeInitialSummaryLane(
          wordBase, treeBase: clearBase, leafWordCount: leafWordCount, level: level,
          laneIndex: childWordIndex, value: nonzero)
      }
      level += 1
    }
  }

  /// Write one summary lane before publication. This is the static half of
  /// the instance formation rebuild used for externally seeded leaf bits.
  // Invariant: the caller is single-threaded pre-publication and supplies an
  // index inside the fixed layout it already validated.
  @_semantics("tarwin.context.any")
  private static func writeInitialSummaryLane(
    _ wordBase: UnsafeMutablePointer<KernelAtomicUInt64>, treeBase: Int,
    leafWordCount: Int, level: Int, laneIndex: Int, value: UInt64
  ) {
    let wordIndex = laneIndex / 8
    let word = unsafe wordBase.advanced(
      by: treeBase + levelOffset(forLeafWordCount: leafWordCount, level: level) + wordIndex)
    let shift = UInt64((laneIndex & 7) * 8)
    let laneMask = UInt64(0xff) << shift
    let old = unsafe word.pointee.loadSeqCst()
    unsafe word.pointee.storeSeqCst((old & ~laneMask) | ((value & 0xff) << shift))
  }

  /// Deinitialize words made by `initializeWords` after every processor has
  /// stopped using every bitset view over them.
  // Invariant: the caller of this `@unsafe` function vouches that `words`
  // came from `initializeWords` and no bitset view still uses them.
  @_semantics("tarwin.context.any")
  @unsafe public static func deinitializeWords(
    _ words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  ) {
    guard let base = words.baseAddress else { return }
    unsafe base.deinitialize(count: words.count)
  }

  /// Deinitialize words made by `initializeSummaryWords` after every
  /// processor has stopped using every bitset view over them.
  // Invariant: the caller of this `@unsafe` function vouches that `words`
  // came from `initializeSummaryWords` and no bitset view still uses them.
  @_semantics("tarwin.context.any")
  @unsafe public static func deinitializeSummaryWords(
    _ words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  ) {
    guard let base = words.baseAddress else { return }
    unsafe base.deinitialize(count: words.count)
  }

  /// Form a view over initialized leaf and summary words.
  ///
  /// Formation does not mutate storage, so any processor may form its own
  /// view after publication. Words made by `initializeWords` and
  /// `initializeSummaryWords` already describe an empty bitmap. If the caller
  /// seeded leaf bits by another means, it must call
  /// `rebuildSummaryDuringInitialization` once before publication. Returns
  /// `nil` for a zero bit count, insufficient storage or a bit count above
  /// the supplied leaf storage.
  // Invariant: the caller keeps both buffers pinned and does not mutate them
  // except through this view; initialization is single-threaded publication.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    words: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    summary: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    bitCount: Int
  ) {
    let leafWordCount = Self.wordCount(forBitCount: bitCount)
    let treeWords = Self.summaryWordCount(forLeafWordCount: leafWordCount) / 2
    guard bitCount > 0, leafWordCount <= words.count,
      Self.summaryWordCount(forLeafWordCount: leafWordCount) <= summary.count,
      leafWordCount > 0
    else { return nil }
    unsafe self.words = words
    unsafe self.summary = summary
    self.bitCount = bitCount
    self.leafWordCount = leafWordCount
    self.leafGroupCount = Self.roundedUp(leafWordCount, by: Self.leafWordsPerGroup)
    self.treeWordCount = treeWords
    self.levelCount = Self.levelCount(forLeafWordCount: leafWordCount)
  }

  /// Number of addressable bits.
  @_semantics("tarwin.context.any")
  public var capacity: Int { bitCount }

  /// Test one bit with relaxed ordering. Use only when another ordered edge
  /// already proves the bit's meaning.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func containsRelaxed(_ bit: Int) -> Bool {
    guard let location = unsafe location(bit) else { return false }
    return unsafe location.word.pointee.loadRelaxed() & location.mask != 0
  }

  /// Test one bit with acquire ordering, observing what its publication made
  /// visible when the bit is set.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func containsAcquire(_ bit: Int) -> Bool {
    guard let location = unsafe location(bit) else { return false }
    return unsafe location.word.pointee.loadAcquire() & location.mask != 0
  }

  /// Test one bit in the architecture's total seq-cst order.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func containsSeqCst(_ bit: Int) -> Bool {
    guard let location = unsafe location(bit) else { return false }
    return unsafe location.word.pointee.loadSeqCst() & location.mask != 0
  }

  /// Atomically set one bit with relaxed ordering and return whether it had
  /// already been set. Summary repair is still seq-cst so the index's repair
  /// order does not depend on the caller's bit ordering.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetRelaxed(_ bit: Int) -> Bool? {
    testAndSet(bit, ordering: .relaxed)
  }

  /// Atomically set one bit with acquire ordering and return whether it had
  /// already been set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetAcquire(_ bit: Int) -> Bool? {
    testAndSet(bit, ordering: .acquire)
  }

  /// Atomically set one bit with release ordering and return whether it had
  /// already been set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetRelease(_ bit: Int) -> Bool? {
    testAndSet(bit, ordering: .release)
  }

  /// Atomically set one bit with acq_rel ordering and return whether it had
  /// already been set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetAcqRel(_ bit: Int) -> Bool? {
    testAndSet(bit, ordering: .acqRel)
  }

  /// Atomically set one bit in the architecture's total seq-cst order and
  /// return whether it had already been set. Out-of-range indices return nil.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetSeqCst(_ bit: Int) -> Bool? {
    testAndSet(bit, ordering: .seqCst)
  }

  /// Atomically clear one bit with relaxed ordering and return whether it
  /// had been set. Summary repair is still seq-cst so the index's repair
  /// order does not depend on the caller's bit ordering.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearRelaxed(_ bit: Int) -> Bool? {
    testAndClear(bit, ordering: .relaxed)
  }

  /// Atomically clear one bit with acquire ordering and return whether it
  /// had been set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearAcquire(_ bit: Int) -> Bool? {
    testAndClear(bit, ordering: .acquire)
  }

  /// Atomically clear one bit with release ordering and return whether it
  /// had been set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearRelease(_ bit: Int) -> Bool? {
    testAndClear(bit, ordering: .release)
  }

  /// Atomically clear one bit with acq_rel ordering and return whether it
  /// had been set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearAcqRel(_ bit: Int) -> Bool? {
    testAndClear(bit, ordering: .acqRel)
  }

  /// Atomically clear one bit in the architecture's total seq-cst order and
  /// return whether it had been set. Out-of-range indices return nil.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearSeqCst(_ bit: Int) -> Bool? {
    testAndClear(bit, ordering: .seqCst)
  }

  /// Return the lowest set bit using relaxed leaf validation. Summary lanes
  /// remain seq-cst repair indexes; the relaxed ordering applies to the bit
  /// payload edge only and requires surrounding synchronization.
  @_semantics("tarwin.context.any")
  public borrowing func firstSetRelaxed() -> Int? {
    firstBit(set: true, ordering: .relaxed)
  }

  /// Return the lowest set bit using acquire leaf validation.
  @_semantics("tarwin.context.any")
  public borrowing func firstSetAcquire() -> Int? {
    firstBit(set: true, ordering: .acquire)
  }

  /// Return the lowest set bit using the set-present summary tree.
  ///
  /// The result is exact when no mutation overlaps the scan. A concurrent
  /// mutation may cause additional constant-size leaf-group validation or a
  /// result ordered before that mutation; the authoritative leaf load remains
  /// atomic.
  @_semantics("tarwin.context.any")
  public borrowing func firstSetSeqCst() -> Int? {
    firstBit(set: true, ordering: .seqCst)
  }

  /// Return the lowest clear bit using relaxed leaf validation. Spare bits
  /// above `capacity` are never returned.
  @_semantics("tarwin.context.any")
  public borrowing func firstClearRelaxed() -> Int? {
    firstBit(set: false, ordering: .relaxed)
  }

  /// Return the lowest clear bit using acquire leaf validation. Spare bits
  /// above `capacity` are never returned.
  @_semantics("tarwin.context.any")
  public borrowing func firstClearAcquire() -> Int? {
    firstBit(set: false, ordering: .acquire)
  }

  /// Return the lowest clear bit using the clear-present summary tree.
  ///
  /// Spare bits above `capacity` are never returned. The concurrent-scan
  /// contract is the same as `firstSetSeqCst`.
  @_semantics("tarwin.context.any")
  public borrowing func firstClearSeqCst() -> Int? {
    firstBit(set: false, ordering: .seqCst)
  }

  /// Claim the lowest clear bit by atomically setting it with acq_rel
  /// ownership ordering. This is the normal allocation-map operation: the
  /// successful claimant both observes prior protected state and publishes
  /// the bit as unavailable.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClearAcqRel() -> Int? {
    while true {
      guard let candidate = firstClearAcquire() else { return nil }
      if testAndSetAcqRel(candidate) == false { return candidate }
    }
  }

  /// Claim the lowest clear bit by atomically setting it.
  ///
  /// A successful result is owned exactly once: competing claims can observe
  /// the same candidate, but only the atomic read-modify-write that changes
  /// it from clear to set owns the transition. Selection cost does not grow
  /// with bitmap width apart from the logarithmic tree descent and
  /// contention retries.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClearSeqCst() -> Int? {
    while true {
      guard let candidate = firstClearSeqCst() else { return nil }
      if testAndSetSeqCst(candidate) == false { return candidate }
    }
  }

  /// Mask of valid bits in a leaf word.
  @_semantics("tarwin.context.any")
  private func validMask(wordIndex: Int) -> UInt64 {
    let remainder = bitCount & 63
    guard remainder != 0, wordIndex == leafWordCount - 1 else { return UInt64.max }
    return (UInt64(1) << UInt64(remainder)) - 1
  }

  // Invariant: `bit` is checked against `bitCount`, which the initializer
  // checked against `words.count * 64`; therefore `bit / 64` is inside the
  // pinned initialized atomic-word buffer.
  @_semantics("tarwin.context.any")
  private borrowing func location(
    _ bit: Int
  ) -> (word: UnsafeMutablePointer<KernelAtomicUInt64>, mask: UInt64)? {
    guard bit >= 0, bit < bitCount, let base = unsafe words.baseAddress else { return nil }
    return (unsafe base.advanced(by: bit / 64), UInt64(1) << UInt64(bit & 63))
  }

  /// Set one bit with the public entry point's static ordering, then repair
  /// both summary trees before returning.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  private borrowing func testAndSet(_ bit: Int, ordering: Ordering) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let update = unsafe bitwiseOr(location.word, mask: location.mask, ordering: ordering)
    propagateLeafTransition(
      leafWordIndex: bit / 64, oldValue: update.oldValue, newValue: update.newValue)
    return unsafe update.oldValue & location.mask != 0
  }

  /// Clear one bit with the public entry point's static ordering, then
  /// repair both summary trees before returning.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  private borrowing func testAndClear(_ bit: Int, ordering: Ordering) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let update = unsafe bitwiseAnd(location.word, mask: ~location.mask, ordering: ordering)
    propagateLeafTransition(
      leafWordIndex: bit / 64, oldValue: update.oldValue, newValue: update.newValue)
    return unsafe update.oldValue & location.mask != 0
  }

  /// Dispatch one atomic or. The case is constant at every public entry
  /// point, so specialization leaves the same instruction selection as a
  /// hand-written ordering-specific operation.
  // Invariant: the caller supplies a pointer formed by `location`; only the
  // atomic operation selected here touches the word.
  @_semantics("tarwin.context.any")
  private borrowing func bitwiseOr(
    _ word: UnsafeMutablePointer<KernelAtomicUInt64>, mask: UInt64, ordering: Ordering
  ) -> (oldValue: UInt64, newValue: UInt64) {
    switch ordering {
    case .relaxed:
      return unsafe word.pointee.bitwiseOrRelaxed(mask)
    case .acquire:
      return unsafe word.pointee.bitwiseOrAcquire(mask)
    case .release:
      return unsafe word.pointee.bitwiseOrRelease(mask)
    case .acqRel:
      return unsafe word.pointee.bitwiseOrAcqRel(mask)
    case .seqCst:
      return unsafe word.pointee.bitwiseOrSeqCst(mask)
    }
  }

  /// Dispatch one atomic and with the same specialization rule as
  /// `bitwiseOr`.
  // Invariant: the caller supplies a pointer formed by `location`; only the
  // atomic operation selected here touches the word.
  @_semantics("tarwin.context.any")
  private borrowing func bitwiseAnd(
    _ word: UnsafeMutablePointer<KernelAtomicUInt64>, mask: UInt64, ordering: Ordering
  ) -> (oldValue: UInt64, newValue: UInt64) {
    switch ordering {
    case .relaxed:
      return unsafe word.pointee.bitwiseAndRelaxed(mask)
    case .acquire:
      return unsafe word.pointee.bitwiseAndAcquire(mask)
    case .release:
      return unsafe word.pointee.bitwiseAndRelease(mask)
    case .acqRel:
      return unsafe word.pointee.bitwiseAndAcqRel(mask)
    case .seqCst:
      return unsafe word.pointee.bitwiseAndSeqCst(mask)
    }
  }

  /// Load one authoritative leaf word for scan validation. Release-only
  /// mutation cases are not produced by scan entry points; they use seq-cst
  /// here so the internal helper remains total over `Ordering`.
  // Invariant: the caller forms the word pointer inside the pinned leaf
  // storage and this helper touches it only atomically.
  @_semantics("tarwin.context.any")
  private borrowing func loadLeaf(
    _ word: UnsafeMutablePointer<KernelAtomicUInt64>, ordering: Ordering
  ) -> UInt64 {
    switch ordering {
    case .relaxed:
      return unsafe word.pointee.loadRelaxed()
    case .acquire:
      return unsafe word.pointee.loadAcquire()
    case .release, .acqRel, .seqCst:
      return unsafe word.pointee.loadSeqCst()
    }
  }

  /// Update both trees after the authoritative leaf-word read-modify-write.
  /// `oldValue` and `newValue` are the exact serialized values of that RMW,
  /// so state transitions counted here sum to the leaf state after all
  /// overlapping mutations complete.
  @_semantics("tarwin.context.any")
  private borrowing func propagateLeafTransition(
    leafWordIndex: Int, oldValue: UInt64, newValue: UInt64
  ) {
    let valid = validMask(wordIndex: leafWordIndex)
    let oldBits = oldValue & valid
    let newBits = newValue & valid

    let oldNonempty = oldBits != 0
    let newNonempty = newBits != 0
    if oldNonempty != newNonempty {
      propagate(treeBase: 0, leafWordIndex: leafWordIndex, delta: newNonempty ? 1 : -1)
    }

    let oldNotFull = oldBits != valid
    let newNotFull = newBits != valid
    if oldNotFull != newNotFull {
      propagate(
        treeBase: treeWordCount, leafWordIndex: leafWordIndex, delta: newNotFull ? 1 : -1)
    }
  }

  /// Propagate one bottom-level state transition. A lane is eight bits wide;
  /// updates are compare-exchange loops so concurrent lanes in the same word
  /// never overwrite one another. If a parent lane does not cross the
  /// zero/nonzero boundary the remainder of the path is already correct.
  @_semantics("tarwin.context.any")
  private borrowing func propagate(treeBase: Int, leafWordIndex: Int, delta: Int) {
    var laneIndex = leafWordIndex / Self.leafWordsPerGroup
    var level = 0
    var amount = delta
    while level < levelCount {
      let wordIndex = laneIndex / 8
      let lane = laneIndex & 7
      guard let transition = addLane(
        treeBase: treeBase, level: level, wordIndex: wordIndex, lane: lane, delta: amount)
      else { return }
      let oldEmpty = transition.oldLane == 0
      let newEmpty = transition.newLane == 0
      guard oldEmpty != newEmpty, level + 1 < levelCount else { return }
      amount = newEmpty ? -1 : 1
      laneIndex = wordIndex
      level += 1
    }
  }

  /// Add +1 or -1 modulo 256 to one byte lane. At quiescence the count never
  /// exceeds its architectural maximum (eight at every level); modulo
  /// arithmetic only describes transient reordering between overlapping
  /// propagation chains, never a completed state.
  // Invariant: `levelOffset` keeps the index inside the pinned summary buffer;
  // the CAS retries until either this lane update is serialized or another
  // serialized update supplies the value used for the next attempt.
  @_semantics("tarwin.context.any")
  private borrowing func addLane(
    treeBase: Int, level: Int, wordIndex: Int, lane: Int, delta: Int
  ) -> (oldLane: UInt64, newLane: UInt64)? {
    guard let word = unsafe summaryWord(treeBase: treeBase, level: level, wordIndex: wordIndex)
    else { return nil }
    let shift = UInt64(lane * 8)
    let laneMask = UInt64(0xff) << shift
    while true {
      let old = unsafe word.pointee.loadSeqCst()
      let oldLane = (old & laneMask) >> shift
      let newLane = delta > 0 ? oldLane &+ 1 : oldLane &- 1
      let desired = (old & ~laneMask) | (newLane << shift)
      let exchange = unsafe word.pointee.compareExchangeSeqCst(
        expected: old, desired: desired)
      if exchange.exchanged { return (oldLane, newLane) }
    }
  }

  /// Return the first bit in the requested state. Stale positive lanes are
  /// validated against the authoritative leaf words and then skipped strictly
  /// in increasing leaf-group order, so concurrent false positives cannot
  /// cause a livelock within one scan unless new mutations keep arriving.
  @_semantics("tarwin.context.any")
  private borrowing func firstBit(set: Bool, ordering: Ordering) -> Int? {
    let treeBase = set ? 0 : treeWordCount
    let topWeight = leafGroupsPerLane(level: levelCount - 1)
    var minimumGroup = 0
    while minimumGroup < leafGroupCount {
      guard let group = firstLeafGroup(
        treeBase: treeBase, minimum: minimumGroup, level: levelCount - 1, nodeStart: 0,
        weight: topWeight)
      else { return nil }
      if let bit = scanLeafGroup(group, set: set, ordering: ordering) { return bit }
      minimumGroup = group + 1
    }
    return nil
  }

  /// Descend one tree for the first nonzero lane representing a leaf group
  /// at or after `minimum`. Depth is bounded by the layout: even an
  /// `Int`-sized bitmap needs fewer than twenty 8-way levels, and practical
  /// kernel bitmaps need only a few.
  // Invariant: `summaryWord` validates every level and word index against
  // the fixed layout before a pinned atomic word is dereferenced.
  @_semantics("tarwin.context.any")
  @_semantics("tarwin.recursion.bound.20")
  private borrowing func firstLeafGroup(
    treeBase: Int, minimum: Int, level: Int, nodeStart: Int, weight: Int
  ) -> Int? {
    let span = weight * 8
    guard span > 0 else { return nil }
    let wordIndex = nodeStart / span
    guard let wordPointer = unsafe summaryWord(
      treeBase: treeBase, level: level, wordIndex: wordIndex)
    else { return nil }
    let word = unsafe wordPointer.pointee.loadSeqCst()
    if word == 0 { return nil }

    for lane in 0..<8 {
      let shift = UInt64(lane * 8)
      if (word >> shift) & 0xff == 0 { continue }
      let childStart = nodeStart + lane * weight
      if childStart + weight <= minimum { continue }
      if level == 0 {
        if childStart >= minimum, childStart < leafGroupCount { return childStart }
      } else if let found = firstLeafGroup(
        treeBase: treeBase, minimum: minimum, level: level - 1, nodeStart: childStart,
        weight: weight / 8)
      {
        return found
      }
    }
    return nil
  }

  /// Validate a leaf group selected by a tree. This loop has a hard bound of
  /// eight atomic words regardless of the bitmap's total width.
  // Invariant: `group` is range-checked before its leaf words are formed,
  // and each word is accessed only atomically inside pinned caller storage.
  @_semantics("tarwin.context.any")
  private borrowing func scanLeafGroup(_ group: Int, set: Bool, ordering: Ordering) -> Int? {
    let firstWord = group * Self.leafWordsPerGroup
    guard firstWord < leafWordCount, let base = unsafe words.baseAddress else { return nil }
    let end = min(firstWord + Self.leafWordsPerGroup, leafWordCount)
    for wordIndex in firstWord..<end {
      let valid = validMask(wordIndex: wordIndex)
      let word = unsafe base.advanced(by: wordIndex)
      let value = unsafe loadLeaf(word, ordering: ordering) & valid
      let matches = set ? value : (~value) & valid
      if matches != 0 {
        let offset = Int(matches.trailingZeroBitCount)
        let bit = wordIndex * 64 + offset
        if bit < bitCount { return bit }
      }
    }
    return nil
  }

  /// Rebuild all counters from existing leaf state while the bitmap is
  /// still being initialized. This is for pinned storage whose leaf bits were
  /// seeded outside the zeroed `initializeWords` path. It must finish before
  /// any processor uses or forms another view over the storage.
  // Invariant: the caller of this `@unsafe` function vouches that rebuilding
  // is single-threaded pre-publication; the initializer validated both buffer
  // sizes, and every index written here is inside that fixed layout.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func rebuildSummaryDuringInitialization() {
    guard let summaryBase = unsafe summary.baseAddress,
      let leafBase = unsafe words.baseAddress
    else { return }
    for index in 0..<(treeWordCount * 2) {
      unsafe summaryBase.advanced(by: index).pointee.storeSeqCst(0)
    }

    for tree in 0..<2 {
      let trackingSet = tree == 0
      let treeBase = trackingSet ? 0 : treeWordCount
      for group in 0..<leafGroupCount {
        var count = UInt64(0)
        let firstWord = group * Self.leafWordsPerGroup
        let end = min(firstWord + Self.leafWordsPerGroup, leafWordCount)
        for wordIndex in firstWord..<end {
          let valid = validMask(wordIndex: wordIndex)
          let value = unsafe leafBase.advanced(by: wordIndex).pointee.loadSeqCst() & valid
          let present = trackingSet ? value != 0 : value != valid
          if present { count += 1 }
        }
        writeInitialLane(treeBase: treeBase, level: 0, laneIndex: group, value: count)
      }

      var level = 1
      while level < levelCount {
        let childWidth = Self.levelWidth(forLeafWordCount: leafWordCount, level: level - 1)
        for childWordIndex in 0..<childWidth {
          guard let child = unsafe summaryWord(
            treeBase: treeBase, level: level - 1, wordIndex: childWordIndex)
          else { return }
          let word = unsafe child.pointee.loadSeqCst()
          var nonzero = UInt64(0)
          for lane in 0..<8 {
            if (word >> UInt64(lane * 8)) & 0xff != 0 { nonzero += 1 }
          }
          writeInitialLane(
            treeBase: treeBase, level: level, laneIndex: childWordIndex, value: nonzero)
        }
        level += 1
      }
    }
  }

  /// Write one lane during single-threaded formation by read-modify-write of
  /// its containing atomic summary word.
  // Invariant: formation is single-threaded and `summaryWord` has already
  // validated the containing word inside pinned summary storage.
  @_semantics("tarwin.context.any")
  private func writeInitialLane(treeBase: Int, level: Int, laneIndex: Int, value: UInt64) {
    guard let word = unsafe summaryWord(
      treeBase: treeBase, level: level, wordIndex: laneIndex / 8)
    else { return }
    let shift = UInt64((laneIndex & 7) * 8)
    let laneMask = UInt64(0xff) << shift
    let old = unsafe word.pointee.loadSeqCst()
    unsafe word.pointee.storeSeqCst((old & ~laneMask) | ((value & 0xff) << shift))
  }

  /// Resolve a summary word after checking it against the fixed level width.
  // Invariant: the width calculation is exactly the storage layout validated
  // by the initializer, so a successful result stays inside `summary`.
  @_semantics("tarwin.context.any")
  private borrowing func summaryWord(
    treeBase: Int, level: Int, wordIndex: Int
  ) -> UnsafeMutablePointer<KernelAtomicUInt64>? {
    guard level >= 0, level < levelCount,
      wordIndex >= 0,
      wordIndex < Self.levelWidth(forLeafWordCount: leafWordCount, level: level),
      let base = unsafe summary.baseAddress
    else { return nil }
    return unsafe base.advanced(by: treeBase + levelOffset(level) + wordIndex)
  }

  @_semantics("tarwin.context.any")
  private func levelOffset(_ level: Int) -> Int {
    Self.levelOffset(forLeafWordCount: leafWordCount, level: level)
  }

  @_semantics("tarwin.context.any")
  private static func levelOffset(forLeafWordCount leafWordCount: Int, level: Int) -> Int {
    var width = bottomWidth(forLeafWordCount: leafWordCount)
    var offset = 0
    for _ in 0..<level {
      offset += width
      width = roundedUp(width, by: 8)
    }
    return offset
  }

  /// Number of leaf groups covered by one lane at `level`; level zero lanes
  /// cover one leaf group directly, level one lanes cover eight and so on.
  @_semantics("tarwin.context.any")
  private func leafGroupsPerLane(level: Int) -> Int {
    var result = 1
    for _ in 0..<level { result *= 8 }
    return result
  }

  @_semantics("tarwin.context.any")
  private static func bottomWidth(forLeafWordCount leafWordCount: Int) -> Int {
    roundedUp(roundedUp(leafWordCount, by: leafWordsPerGroup), by: 8)
  }

  @_semantics("tarwin.context.any")
  private static func levelWidth(forLeafWordCount leafWordCount: Int, level: Int) -> Int {
    var width = bottomWidth(forLeafWordCount: leafWordCount)
    for _ in 0..<level { width = roundedUp(width, by: 8) }
    return width
  }

  @_semantics("tarwin.context.any")
  private static func levelCount(forLeafWordCount leafWordCount: Int) -> Int {
    var width = bottomWidth(forLeafWordCount: leafWordCount)
    var count = 1
    while width > 1 {
      width = roundedUp(width, by: 8)
      count += 1
    }
    return count
  }

  @_semantics("tarwin.context.any")
  private static func roundedUp(_ value: Int, by divisor: Int) -> Int {
    guard value > 0 else { return 0 }
    return (value - 1) / divisor + 1
  }
}
