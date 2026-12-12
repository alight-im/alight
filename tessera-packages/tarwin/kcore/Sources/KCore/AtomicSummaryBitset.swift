/// A processor-shared bitmap with a scalable atomic selection index.
///
/// `KernelAtomicBitset` makes individual bit mutations atomic but its scans
/// are linear in the bitmap width. `KernelAtomicSummaryBitset` adds two
/// caller-pinned summary trees: one counts set bits and one counts valid
/// clear bits in every fixed subtree. A nonzero lane therefore also means
/// that the subtree contains the tracked state. A first-set, first-clear or
/// single-bit claim scan descends one tree and then examines at most one fixed
/// group of eight leaf words, so its cost is logarithmic in the bitmap width
/// rather than linear. The same exact population lanes answer whole-bitmap
/// counts, population-order rank queries and rank selection without scanning
/// unrelated leaf storage.
///
/// Contiguous first-fit claiming uses the clear-population tree as pruning
/// evidence rather than as a maximum-run index: quiescent clear-empty subtrees
/// are skipped in leaf order, while clear-bearing leaf groups are validated in
/// the authoritative words. That scan's honest cost follows candidate position,
/// fragmentation and extent width; the exact compare-exchange/rollback half of
/// the operation is what makes ownership exact under concurrency.
///
/// The leaf word is the authoritative atomic state. Summary lanes are
/// repaired by the mutating operation before that operation returns; a scan
/// always validates its selected leaf word atomically. While a mutation is
/// still running a scan may observe a stale positive summary lane, backtrack
/// and inspect another lane. Once no mutation is in flight the summary is
/// exact. This weakly consistent concurrent-scan contract is intentional: it
/// keeps bit mutation lock-free without requiring a multiword atomic snapshot.
/// Every summary lane is one full machine word. Packing several small lanes
/// into one atomic word would let transiently reordered propagation wrap a
/// narrow counter and alias distinct populations; full-width lanes make that
/// wrap unreachable in any machine-configuration lifetime while also keeping
/// unrelated lanes from provoking compare-exchange retries.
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
  /// Two concatenated population-count trees: first set bits, then valid clear bits.
  private let summary: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  /// Number of addressable bits; spare bits in the final leaf word do not
  /// exist from the bitmap's point of view.
  public let bitCount: Int
  private let leafWordCount: Int
  private let leafGroupCount: Int
  private let treeWordCount: Int
  private let levelCount: Int

  /// Leaf words summarized by one bottom counter. Eight keeps validation of
  /// a selected group short while one full-width lane still counts every leaf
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

  /// Number of atomic summary words required for both population trees.
  ///
  /// The layout is fixed for a leaf width. Level zero has one full-width
  /// population counter per group of up to eight leaf words. Each higher
  /// counter sums up to eight child counters. This keeps summary storage at a
  /// fixed fraction of the leaf bitmap while making each descent step a
  /// constant-size bounded scan of child counters.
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

  /// Initialize summary words for an empty bitmap of `bitCount` valid bits in
  /// caller-pinned raw storage. The set-population tree is zero and the
  /// clear-population tree is populated with the exact number of valid bits in
  /// every subtree, including a partial final leaf word.
  // Invariant: this writes every word before publication, so no atomic cell
  // is observed before initialization.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeSummaryWords(
    _ storage: UnsafeMutableRawBufferPointer, bitCount: Int
  ) -> UnsafeMutableBufferPointer<KernelAtomicUInt64>? {
    let leafWordCount = wordCount(forBitCount: bitCount)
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
    unsafe seedEmptyClearTree(wordBase, bitCount: bitCount, leafWordCount: leafWordCount)
    return unsafe UnsafeMutableBufferPointer(start: wordBase, count: count)
  }

  /// Populate the clear-population tree for an empty leaf bitmap. Bottom
  /// lanes count valid clear bits in their fixed eight-word groups, including
  /// the exact partial final leaf, and upper lanes sum child populations. The
  /// set-population tree remains zero.
  // Invariant: this runs inside `initializeSummaryWords` before publication,
  // so the atomic words are initialized but no processor can race the lane
  // writes; all indexes come from the same fixed layout that sized the buffer.
  @_semantics("tarwin.context.any")
  private static func seedEmptyClearTree(
    _ wordBase: UnsafeMutablePointer<KernelAtomicUInt64>, bitCount: Int, leafWordCount: Int
  ) {
    let treeWords = summaryWordCount(forLeafWordCount: leafWordCount) / 2
    let clearBase = treeWords
    let groups = roundedUp(leafWordCount, by: leafWordsPerGroup)
    for group in 0..<groups {
      let firstWord = group * leafWordsPerGroup
      let endWord = min(firstWord + leafWordsPerGroup, leafWordCount)
      var count = UInt64(0)
      for wordIndex in firstWord..<endWord {
        count += UInt64(min(64, bitCount - wordIndex * 64))
      }
      unsafe writeInitialSummaryLane(
        wordBase, treeBase: clearBase, leafWordCount: leafWordCount, level: 0,
        laneIndex: group, value: count)
    }

    let levels = levelCount(forLeafWordCount: leafWordCount)
    var level = 1
    while level < levels {
      let laneCount = levelWidth(forLeafWordCount: leafWordCount, level: level)
      let childWidth = levelWidth(forLeafWordCount: leafWordCount, level: level - 1)
      for laneIndex in 0..<laneCount {
        var population = UInt64(0)
        let firstChild = laneIndex * 8
        let end = min(firstChild + 8, childWidth)
        for childLane in firstChild..<end {
          let child = unsafe wordBase.advanced(
            by: clearBase + levelOffset(forLeafWordCount: leafWordCount, level: level - 1)
              + childLane)
          population += unsafe child.pointee.loadSeqCst()
        }
        unsafe writeInitialSummaryLane(
          wordBase, treeBase: clearBase, leafWordCount: leafWordCount, level: level,
          laneIndex: laneIndex, value: population)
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
    let lane = unsafe wordBase.advanced(
      by: treeBase + levelOffset(forLeafWordCount: leafWordCount, level: level) + laneIndex)
    unsafe lane.pointee.storeSeqCst(value)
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

  /// Return the lowest set bit using the set-population summary tree.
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

  /// Return the lowest clear bit using the clear-population summary tree.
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

  /// Claim the first contiguous run of `length` clear bits whose first bit
  /// is a multiple of `alignment`. This is the alignment-one form of
  /// `claimFirstClearRun(length:alignment:)`; ownership, rollback and the
  /// publication boundary are exactly those documented there.
  // Invariant: one is a valid power-of-two alignment, so the generalized
  // operation performs the validated scan, atomic claims and exact rollback.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClearRun(length: Int) -> Int? {
    claimFirstClearRun(length: length, alignment: 1)
  }

  /// Claim the first contiguous run of `length` clear bits whose first bit
  /// index is a multiple of `alignment`. The alignment is in bit-index units,
  /// must be nonzero and must be a power of two; index zero is aligned for
  /// every valid alignment. A successful claimant owns every bit of the
  /// returned extent exactly once because every affected word-local part is
  /// compare-exchanged while it is entirely clear. Contention after some
  /// words have been claimed rolls exactly those words back before another
  /// scan, so a retry never leaks partial ownership.
  ///
  /// Candidate selection uses the clear-population tree to skip quiescent
  /// subtrees that contain no clear bit, then validates authoritative leaf
  /// words with acquire ordering. It is not one multiword atomic snapshot:
  /// concurrent mutation can make the scan miss a run that appears or is
  /// being repaired while the scan is in flight. Once mutation is quiescent
  /// the scan selects exactly the lowest aligned start. Selection cost follows
  /// the position and fragmentation of clear runs plus the extent's leaf-word
  /// count. In the worst fragmented failure case that cost can still follow
  /// the bitmap width; the tree prevents every unsuccessful scan from being
  /// an unconditional linear scan, while successful ownership remains exact
  /// regardless of the scan's consistency. As with exact reservation, a run
  /// is not one multiword atomic publication and observers can transiently
  /// see partial claim or rollback states.
  // Invariant: malformed lengths and alignments are refused before scanning.
  // The scan only reads pinned words atomically; `claimValidatedRun` performs
  // every mutation under an extent proof, and rollback preserves bits owned
  // by other processors.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClearRun(length: Int, alignment: Int) -> Int? {
    guard length > 0, length <= bitCount, alignment > 0,
      alignment & (alignment - 1) == 0
    else { return nil }
    while true {
      guard let start = firstClearRunCandidate(length: length, alignment: alignment) else {
        return nil
      }
      if claimValidatedRun(start: start, length: length) { return start }
    }
  }

  /// Exact number of set bits when no mutation overlaps the query. The count
  /// is read from the population tree root rather than by scanning leaf
  /// storage. Concurrent propagation is deliberately weakly consistent, as
  /// with first-bit selection; once every mutator has returned the root is
  /// exact again.
  // Invariant: the root lane is lane zero of the highest fixed level and is
  // read only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func countSetSeqCst() -> Int {
    count(set: true)
  }

  /// Exact number of valid clear bits when no mutation overlaps the query.
  /// Spare bits in the final leaf word are never counted.
  // Invariant: the root lane is lane zero of the highest fixed level and is
  // read only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func countClearSeqCst() -> Int {
    count(set: false)
  }

  /// Number of set bits at indices below `bit`. `bit` may equal `capacity`,
  /// which makes the query exactly `countSetSeqCst`; outside that closed
  /// range the query is refused. Complete covering subtrees are summed
  /// through the population tree and at most one partial eight-word leaf
  /// group is inspected, so quiescent cost follows tree height rather than
  /// `bit` or the bitmap width.
  // Invariant: the range proof keeps every leaf index inside pinned storage;
  // summary lanes and leaf words are touched only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func rankSetSeqCst(before bit: Int) -> Int? {
    rank(before: bit, set: true)
  }

  /// Number of valid clear bits at indices below `bit`, with the same range,
  /// cost and weakly consistent concurrent-scan contract as
  /// `rankSetSeqCst(before:)`.
  // Invariant: the range proof keeps every leaf index inside pinned storage;
  // summary lanes and leaf words are touched only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func rankClearSeqCst(before bit: Int) -> Int? {
    rank(before: bit, set: false)
  }

  /// Index of the zero-based `rank`th set bit, or nil when the bitmap has at
  /// most `rank` bits set. The descent chooses one child at every population
  /// tree level and scans at most the fixed fanout plus one eight-word leaf
  /// group, so sparse or dense quiescent selection does not scan the bitmap.
  /// A concurrent mutation can make the weakly consistent tree describe an
  /// older or newer population mixture; in that case the operation may fail
  /// rather than inventing a multiword snapshot. Once mutation is quiescent
  /// the result is exact.
  // Invariant: the root-count admission bounds `rank`; every child lane index
  // is validated against the fixed level width before use, and the final bit
  // is read from an authoritative atomic leaf word.
  @_semantics("tarwin.context.any")
  public borrowing func selectSetSeqCst(_ rank: Int) -> Int? {
    select(rank, set: true)
  }

  /// Index of the zero-based `rank`th valid clear bit, or nil when the
  /// bitmap has at most `rank` valid clear bits. Its range, cost and
  /// concurrent-scan contract are those of `selectSetSeqCst(_:)`.
  // Invariant: the root-count admission bounds `rank`; every child lane index
  // is validated against the fixed level width before use, and the final bit
  // is read from an authoritative atomic leaf word.
  @_semantics("tarwin.context.any")
  public borrowing func selectClearSeqCst(_ rank: Int) -> Int? {
    select(rank, set: false)
  }

  /// Mutable evidence carried by one in-order contiguous-run scan. The scan
  /// is private to one operation and never published; `candidate` is the
  /// first aligned start proved inside the leaf-run fragment visited so far.
  private struct ClearRunScan {
    var consecutive = 0
    var runStart = 0
    var candidate: Int?
  }

  /// First aligned start inside one clear run, or nil when the run cannot
  /// hold `length` bits at a multiple of `alignment`. `runEnd` is exclusive.
  /// The bit index zero is aligned for every valid alignment, so an alignment
  /// wider than the bitmap is exact rather than malformed in itself.
  // Invariant: all inputs are nonnegative, `runEnd >= runStart`, and the
  // power-of-two alignment was validated by the public entry. The rounding
  // addition is explicitly refused before it can overflow Int.
  @_semantics("tarwin.context.any")
  private static func alignedRunCandidate(
    runStart: Int, runEnd: Int, length: Int, alignment: Int
  ) -> Int? {
    guard runEnd - runStart >= length else { return nil }
    let remainder = runStart & (alignment - 1)
    var start = runStart
    if remainder != 0 {
      let advance = alignment - remainder
      guard runStart <= Int.max - advance else { return nil }
      start = runStart + advance
    }
    return start <= runEnd - length ? start : nil
  }

  /// Fold one authoritative leaf bit into the in-order run scan. A set bit
  /// is a hard boundary for every contiguous extent; a clear bit extends the
  /// current fragment. Once the fragment is long enough, alignment may still
  /// move the candidate later inside the same fragment, so the aligned-start
  /// calculation is repeated as the fragment grows.
  // Invariant: `position` is a valid bit index supplied by leaf scanning;
  // length and alignment were validated before the scan started.
  @_semantics("tarwin.context.any")
  private static func foldClearRunBit(
    position: Int, clear: Bool, length: Int, alignment: Int, scan: inout ClearRunScan
  ) {
    guard clear else {
      scan.consecutive = 0
      return
    }
    if scan.consecutive == 0 { scan.runStart = position }
    scan.consecutive += 1
    guard scan.consecutive >= length, scan.candidate == nil else { return }
    scan.candidate = alignedRunCandidate(
      runStart: scan.runStart, runEnd: position + 1, length: length, alignment: alignment)
  }

  /// Scan one bottom leaf group for the next contiguous-run candidate. At
  /// most eight authoritative atomic leaf words are inspected. Scan state is
  /// deliberately carried across group and subtree boundaries because a run
  /// can cross them; a later hard boundary resets it.
  // Invariant: `group` is range-checked before pinned leaf words are formed.
  // Every load is atomic and masked to valid bits, including a partial final
  // leaf, and positions passed to the folder remain inside `bitCount`.
  @_semantics("tarwin.context.any")
  private borrowing func scanLeafGroupForClearRun(
    group: Int, length: Int, alignment: Int, scan: inout ClearRunScan
  ) -> Bool {
    let firstWord = group * Self.leafWordsPerGroup
    guard firstWord < leafWordCount, let base = unsafe words.baseAddress else { return false }
    let end = min(firstWord + Self.leafWordsPerGroup, leafWordCount)
    for wordIndex in firstWord..<end {
      let valid = validMask(wordIndex: wordIndex)
      let value = unsafe base.advanced(by: wordIndex).pointee.loadAcquire() & valid
      let clear = (~value) & valid
      let bitsInWord = min(64, bitCount - wordIndex * 64)
      for offset in 0..<bitsInWord {
        Self.foldClearRunBit(
          position: wordIndex * 64 + offset,
          clear: clear & (UInt64(1) << UInt64(offset)) != 0,
          length: length, alignment: alignment, scan: &scan)
        if scan.candidate != nil { return true }
      }
    }
    return false
  }

  /// Descend the clear-population tree in leaf-index order until the first
  /// aligned contiguous-run candidate is found. A quiescent zero-population
  /// subtree is entirely set, so skipping it is also a hard boundary for the
  /// scan's cross-subtree run state. A positive lane can be a transient false
  /// positive under concurrent repair; validating its leaves simply costs a
  /// bounded descent and never becomes ownership evidence.
  ///
  /// The recursion depth is bounded by the fixed eight-way tree. Even a
  /// bitmap large enough to consume every `Int` bit needs fewer than twenty
  /// levels; practical machine bitmaps need only a few.
  // Invariant: `summaryWord` validates every level and lane index against
  // the fixed layout before a pinned atomic word is dereferenced. Child lane
  // order is leaf-index order, preserving lowest-first selection.
  @_semantics("tarwin.context.any")
  @_semantics("tarwin.recursion.bound.20")
  private borrowing func scanClearRunLane(
    level: Int, laneIndex: Int, nodeStart: Int, weight: Int,
    length: Int, alignment: Int, scan: inout ClearRunScan
  ) -> Bool {
    guard weight > 0, laneIndex >= 0,
      laneIndex < Self.levelWidth(forLeafWordCount: leafWordCount, level: level),
      let lane = unsafe summaryWord(treeBase: treeWordCount, level: level, laneIndex: laneIndex)
    else { return false }
    if unsafe lane.pointee.loadSeqCst() == 0 {
      scan.consecutive = 0
      return false
    }
    if level == 0 {
      guard nodeStart >= 0, nodeStart < leafGroupCount else { return false }
      return scanLeafGroupForClearRun(
        group: nodeStart, length: length, alignment: alignment, scan: &scan)
    }

    let childWeight = weight / 8
    guard childWeight > 0 else { return false }
    let firstChildLane = laneIndex * 8
    let childWidth = Self.roundedUp(leafGroupCount, by: childWeight)
    guard firstChildLane < childWidth else { return false }
    let laneCount = min(8, childWidth - firstChildLane)
    for slot in 0..<laneCount {
      let childStart = nodeStart + slot * childWeight
      if childStart >= leafGroupCount { break }
      if scanClearRunLane(
        level: level - 1, laneIndex: firstChildLane + slot, nodeStart: childStart,
        weight: childWeight, length: length, alignment: alignment, scan: &scan)
      {
        return true
      }
    }
    return false
  }

  /// Choose the lowest aligned contiguous-run candidate visible to one scan.
  /// The scan reads independent atomic leaves rather than a multiword snapshot;
  /// exact ownership is established only by the later compare-exchange claim.
  /// At quiescence a zero clear-population subtree contains no valid clear
  /// bit, so skipping it cannot pass over a candidate.
  // Invariant: the highest level has exactly one lane. The scan state is
  // local to this call, and every leaf or summary access is atomic inside
  // caller-pinned storage.
  @_semantics("tarwin.context.any")
  private borrowing func firstClearRunCandidate(length: Int, alignment: Int) -> Int? {
    var scan = ClearRunScan()
    _ = scanClearRunLane(
      level: levelCount - 1, laneIndex: 0, nodeStart: 0,
      weight: leafGroupsPerLane(level: levelCount - 1),
      length: length, alignment: alignment, scan: &scan)
    return scan.candidate
  }

  /// Bits of `wordIndex` belonging to the half-open run starting at `start`
  /// and lasting `length` bits. Bits beyond `bitCount` are never part of the
  /// mask even when the final word has spare lanes.
  // Invariant: All arithmetic is on indexes already bounded by `bitCount` at
  // the public entry; the shift counts are reduced below 64 by construction
  // before use.
  @_semantics("tarwin.context.any")
  private func runMask(wordIndex: Int, start: Int, length: Int) -> UInt64 {
    let wordStart = wordIndex * 64
    let wordEnd = wordStart + min(64, bitCount - wordStart)
    let runEnd = start + length
    let lower = max(start, wordStart)
    let upper = min(runEnd, wordEnd)
    guard lower < upper else { return 0 }
    let width = upper - lower
    let lowMask = width == 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    return lowMask << UInt64(lower - wordStart)
  }

  /// Roll back exactly the run bits in successfully claimed words before
  /// `failedWordIndex`, repairing the population trees from the exact atomic
  /// values of every rollback transition. Because the claiming
  /// compare-exchanges proved those bits clear before setting them, no
  /// competing claimant can own one of them; clearing the same mask therefore
  /// rolls back only this claim's transitions. Bits outside the mask may
  /// change concurrently and are preserved by the atomic read-modify-write.
  // Invariant: Every index is derived from a run already bounded by
  // `bitCount`; each rollback mutation is one atomic read-modify-write and
  // its serialized old/new pair is the pair propagated into the counters.
  @_semantics("tarwin.context.any")
  private borrowing func rollbackRun(start: Int, length: Int, before failedWordIndex: Int) {
    guard let base = unsafe words.baseAddress else { return }
    var wordIndex = start / 64
    while wordIndex < failedWordIndex {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      if mask != 0 {
        let update = unsafe base.advanced(by: wordIndex).pointee.bitwiseAndAcqRel(~mask)
        propagateLeafTransition(
          leafWordIndex: wordIndex, oldValue: update.oldValue, newValue: update.newValue)
      }
      wordIndex += 1
    }
  }

  /// Claim every bit of a run already chosen inside the bitmap. True means
  /// the caller owns the whole extent exactly once. False means either an
  /// overlapping bit was already owned or contention made the run unavailable;
  /// every word this operation had claimed before discovering that failure is
  /// rolled back first, so no partial ownership escapes with the false result.
  /// Every successful or rolled-back word transition repairs both population
  /// trees before this operation returns.
  ///
  /// The run is not one multiword atomic publication and other processors can
  /// transiently observe a partial claim or rollback. As with single-bit
  /// first-fit claiming this is correct for allocation maps whose bits mean only
  /// “unavailable”, not for multiword state publication.
  // Invariant: The public entry checks the closed extent against `bitCount`
  // before this helper runs. Every word-local mask is masked to valid bits,
  // every claim is an atomic compare-exchange whose successful old/new pair
  // is propagated exactly once, and rollback receives the first unclaimed
  // word index so it cannot clear another owner's bit.
  @_semantics("tarwin.context.any")
  private borrowing func claimValidatedRun(start: Int, length: Int) -> Bool {
    guard let base = unsafe words.baseAddress else { return false }
    let firstWord = start / 64
    let lastWord = (start + length - 1) / 64
    var wordIndex = firstWord
    var failed = false
    while wordIndex <= lastWord {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      let word = unsafe base.advanced(by: wordIndex)
      while true {
        let old = unsafe word.pointee.loadAcquire()
        if old & mask != 0 {
          failed = true
          break
        }
        if unsafe word.pointee.compareExchangeAcqRel(expected: old, desired: old | mask).exchanged {
          propagateLeafTransition(
            leafWordIndex: wordIndex, oldValue: old, newValue: old | mask)
          break
        }
      }
      if failed { break }
      wordIndex += 1
    }
    if !failed { return true }
    rollbackRun(start: start, length: length, before: wordIndex)
    return false
  }

  /// Claim exactly the contiguous extent beginning at `start` with acq_rel
  /// ownership ordering on each affected word. This is the reservation form
  /// for memory, device vectors or similar resources whose placement is fixed
  /// by external evidence; use `claimFirstClearAcqRel` when placement is the
  /// allocator's choice. A false answer transfers no ownership: every bit
  /// this operation claimed is restored and bits owned by others are never
  /// touched.
  ///
  /// The operation's cost follows the number of leaf words in the extent plus
  /// their bounded summary-repair paths, not the width of the bitmap. It does
  /// not search for free space and therefore does not weaken the scalable
  /// selection contract of the summary trees.
  // Invariant: The subtraction in the extent check cannot wrap because both
  // inputs are checked nonnegative first. `claimValidatedRun` performs every
  // atomic mutation, rollback and summary propagation under the extent proof.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func claimRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= bitCount - start else { return false }
    return claimValidatedRun(start: start, length: length)
  }

  /// Clear an owned contiguous run with release ordering on every affected
  /// word and return whether the extent is inside the bitmap. The caller must
  /// own the bits; the primitive deliberately has no owner table. Like the
  /// claiming operation this is exact independence for every bit, not one
  /// multiword atomic transition. Every word transition repairs both population
  /// trees before the operation returns.
  // Invariant: `start` and `length` are bounds-checked before use; every
  // word-local mask is masked to valid bits, and each atomic transition's
  // serialized old/new pair is propagated exactly once into the counters.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func clearRunRelease(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= bitCount - start,
      let base = unsafe words.baseAddress
    else { return false }
    var wordIndex = start / 64
    let lastWord = (start + length - 1) / 64
    while wordIndex <= lastWord {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      if mask != 0 {
        let update = unsafe base.advanced(by: wordIndex).pointee.bitwiseAndRelease(~mask)
        propagateLeafTransition(
          leafWordIndex: wordIndex, oldValue: update.oldValue, newValue: update.newValue)
      }
      wordIndex += 1
    }
    return true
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

  /// Update both population trees after the authoritative leaf-word
  /// read-modify-write. `oldValue` and `newValue` are the exact serialized
  /// values of that RMW, so their population deltas sum to the leaf state
  /// after all overlapping mutations complete. A no-op RMW has delta zero in
  /// both trees and does not touch summary storage.
  @_semantics("tarwin.context.any")
  private borrowing func propagateLeafTransition(
    leafWordIndex: Int, oldValue: UInt64, newValue: UInt64
  ) {
    let valid = validMask(wordIndex: leafWordIndex)
    let validPopulation = valid.nonzeroBitCount
    let oldSetPopulation = (oldValue & valid).nonzeroBitCount
    let newSetPopulation = (newValue & valid).nonzeroBitCount
    let setDelta = newSetPopulation - oldSetPopulation
    if setDelta != 0 {
      propagate(treeBase: 0, leafWordIndex: leafWordIndex, delta: setDelta)
    }

    let oldClearPopulation = validPopulation - oldSetPopulation
    let newClearPopulation = validPopulation - newSetPopulation
    let clearDelta = newClearPopulation - oldClearPopulation
    if clearDelta != 0 {
      propagate(treeBase: treeWordCount, leafWordIndex: leafWordIndex, delta: clearDelta)
    }
  }

  /// Propagate one population delta through every ancestor. Every lane is one
  /// atomic machine word, so an update cannot overwrite or contend with an
  /// unrelated lane. Atomic additions and subtractions commute in each lane's
  /// modification order; once every mutator has returned, every lane has
  /// received exactly the sum of the serialized leaf-population deltas for its
  /// subtree. Propagation overlapping in time can make an observer's read of
  /// one lane omit mutations whose leaf RMW is already visible, which is the
  /// documented weakly consistent concurrent-scan boundary rather than a
  /// multiword snapshot.
  @_semantics("tarwin.context.any")
  private borrowing func propagate(treeBase: Int, leafWordIndex: Int, delta: Int) {
    var laneIndex = leafWordIndex / Self.leafWordsPerGroup
    var level = 0
    while level < levelCount {
      guard addLane(treeBase: treeBase, level: level, laneIndex: laneIndex, delta: delta)
      else { return }
      laneIndex /= 8
      level += 1
    }
  }

  /// Add one signed population delta to one full-width lane. At quiescence
  /// the count never exceeds the number of valid bits in its subtree. A
  /// transiently reordered signed value is represented modulo the machine
  /// word; the width is so far above every possible leaf population that the
  /// modular value cannot alias another reachable count in any
  /// machine-configuration lifetime.
  // Invariant: `levelOffset` keeps the index inside the pinned summary buffer;
  // the single atomic read-modify-write serializes this counter transition
  // exactly once in the lane's modification order. The delta magnitude is at
  // most one 64-bit leaf word's population change.
  @_semantics("tarwin.context.any")
  private borrowing func addLane(
    treeBase: Int, level: Int, laneIndex: Int, delta: Int
  ) -> Bool {
    guard delta != 0,
      let lane = unsafe summaryWord(treeBase: treeBase, level: level, laneIndex: laneIndex)
    else { return delta == 0 }
    if delta > 0 {
      _ = unsafe lane.pointee.wrappingAddSeqCst(UInt64(delta))
    } else {
      _ = unsafe lane.pointee.wrappingSubSeqCst(UInt64(-delta))
    }
    return true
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
        treeBase: treeBase, minimum: minimumGroup, level: levelCount - 1, laneIndex: 0,
        nodeStart: 0, weight: topWeight)
      else { return nil }
      if let bit = scanLeafGroup(group, set: set, ordering: ordering) { return bit }
      minimumGroup = group + 1
    }
    return nil
  }

  /// Descend one tree for the first nonzero lane representing a leaf group
  /// at or after `minimum`. Depth is bounded by the layout: even an
  /// `Int`-sized bitmap needs fewer than twenty 8-way levels, and practical
  /// kernel bitmaps need only a few. The top level has exactly one lane, so
  /// the search starts at lane zero and descends only the subtree that can
  /// contain `minimum` or a later group.
  // Invariant: `summaryWord` validates every level and lane index against
  // the fixed layout before a pinned atomic word is dereferenced.
  @_semantics("tarwin.context.any")
  @_semantics("tarwin.recursion.bound.20")
  private borrowing func firstLeafGroup(
    treeBase: Int, minimum: Int, level: Int, laneIndex: Int, nodeStart: Int, weight: Int
  ) -> Int? {
    guard laneIndex >= 0,
      laneIndex < Self.levelWidth(forLeafWordCount: leafWordCount, level: level),
      let lane = unsafe summaryWord(treeBase: treeBase, level: level, laneIndex: laneIndex),
      unsafe lane.pointee.loadSeqCst() != 0
    else { return nil }
    return firstLeafGroupInNonzeroLane(
      treeBase: treeBase, minimum: minimum, level: level, laneIndex: laneIndex,
      nodeStart: nodeStart, weight: weight)
  }

  /// Descend a lane already observed nonzero. The observation may be a stale
  /// positive during concurrent mutation, in which case the bounded descent
  /// simply fails and the caller tries the next sibling; it is never a reason
  /// to refresh or reinterpret the authoritative leaf state.
  // Invariant: `summaryWord` validates the first child lane, and `laneCount`
  // bounds every contiguous lane formed from it inside the same pinned level.
  @_semantics("tarwin.context.any")
  @_semantics("tarwin.recursion.bound.20")
  private borrowing func firstLeafGroupInNonzeroLane(
    treeBase: Int, minimum: Int, level: Int, laneIndex: Int, nodeStart: Int, weight: Int
  ) -> Int? {
    guard weight > 0 else { return nil }
    if level == 0 {
      return nodeStart >= minimum && nodeStart < leafGroupCount ? nodeStart : nil
    }

    let childWeight = weight / 8
    guard childWeight > 0 else { return nil }
    let firstChildLane = laneIndex * 8
    // A lane at the child level covers `childWeight` leaf groups, so its
    // width follows directly from the descent weight rather than a second
    // walk through the level-layout recurrence on every hot-path step.
    let childWidth = Self.roundedUp(leafGroupCount, by: childWeight)
    guard firstChildLane < childWidth,
      let childLanes = unsafe summaryWord(
        treeBase: treeBase, level: level - 1, laneIndex: firstChildLane, width: childWidth)
    else { return nil }
    let laneCount = min(8, childWidth - firstChildLane)
    for slot in 0..<laneCount {
      let childStart = nodeStart + slot * childWeight
      if childStart >= leafGroupCount { break }
      if childStart + childWeight <= minimum { continue }
      // The child lanes of this full-width representation are contiguous.
      // Scan them in one tight bounded loop and pay the recursive descent only
      // for a nonzero child; most sibling lanes are empty in a sparse bitmap.
      // The recursive call uses the nonzero observation made here rather than
      // paying a second load for the same lane on the selected path.
      let childLane = firstChildLane + slot
      guard unsafe childLanes.advanced(by: slot).pointee.loadSeqCst() != 0 else { continue }
      if let found = firstLeafGroupInNonzeroLane(
        treeBase: treeBase, minimum: minimum, level: level - 1, laneIndex: childLane,
        nodeStart: childStart, weight: childWeight)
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

  /// Interpret one full-width modular population lane as a signed machine
  /// population. Quiescent values are nonnegative. Interleaved propagation of
  /// independent set and clear deltas can transiently expose a small negative
  /// signed residue even though the unsigned modular bits are large; treating
  /// the lane as two's-complement signed preserves the exact arithmetic
  /// instead of trapping or mistaking that residue for a huge population.
  @_semantics("tarwin.context.any")
  private static func signedPopulation(_ raw: UInt64) -> Int {
    Int(Int64(bitPattern: raw))
  }

  /// Population lanes are exact and nonnegative at quiescence. A negative
  /// transient means a concurrent propagation is still in flight; clamping it
  /// to zero keeps scans monotonic in the bits they can actually validate and
  /// never invents ownership or population.
  @_semantics("tarwin.context.any")
  private static func visiblePopulation(_ raw: UInt64) -> Int {
    max(0, signedPopulation(raw))
  }

  /// Population count of one tree's root lane. A missing lane is impossible
  /// for a well-formed view and is reported as empty rather than used as a
  /// memory-safety failure.
  // Invariant: the highest fixed level has exactly one lane; `summaryWord`
  // validates its index inside pinned summary storage before the atomic load.
  @_semantics("tarwin.context.any")
  private borrowing func count(set: Bool) -> Int {
    let treeBase = set ? 0 : treeWordCount
    guard let root = unsafe summaryWord(
      treeBase: treeBase, level: levelCount - 1, laneIndex: 0)
    else { return 0 }
    return Self.visiblePopulation(unsafe root.pointee.loadSeqCst())
  }

  /// Count the bits in one authoritative leaf word selected by `mask` and
  /// tracked by `set`. `mask` is intersected with the valid-bit mask, so a
  /// partial final leaf never contributes spare bits to either polarity.
  // Invariant: the caller or this proof keeps `wordIndex` below
  // `leafWordCount`; the word is loaded only atomically.
  @_semantics("tarwin.context.any")
  private borrowing func populationInLeaf(
    wordIndex: Int, mask: UInt64, set: Bool
  ) -> Int? {
    guard wordIndex >= 0, wordIndex < leafWordCount,
      let base = unsafe words.baseAddress
    else { return nil }
    let valid = validMask(wordIndex: wordIndex) & mask
    let word = unsafe base.advanced(by: wordIndex)
    let value = unsafe word.pointee.loadSeqCst() & valid
    let setPopulation = value.nonzeroBitCount
    return set ? setPopulation : valid.nonzeroBitCount - setPopulation
  }

  /// Population-order rank implementation. The partial leaf group containing
  /// `bit` is the only leaf storage scanned; every complete group before it
  /// is summed through population lanes while walking toward the root. The
  /// fanout is fixed at eight lanes per level.
  // Invariant: `bit < bitCount` when leaf arithmetic runs, so its leaf and
  // group indexes are inside pinned storage. `summaryWord` validates every
  // population lane before it is atomically loaded.
  @_semantics("tarwin.context.any")
  private borrowing func rank(before bit: Int, set: Bool) -> Int? {
    guard bit >= 0, bit <= bitCount else { return nil }
    if bit == 0 { return 0 }
    if bit == bitCount { return count(set: set) }

    let leaf = bit / 64
    let inside = bit & 63
    let group = leaf / Self.leafWordsPerGroup
    let firstWord = group * Self.leafWordsPerGroup
    var total = 0

    var wordIndex = firstWord
    while wordIndex < leaf {
      guard let population = populationInLeaf(
        wordIndex: wordIndex, mask: UInt64.max, set: set)
      else { return nil }
      total += population
      wordIndex += 1
    }
    if inside != 0 {
      let lowMask = (UInt64(1) << UInt64(inside)) - 1
      guard let population = populationInLeaf(wordIndex: leaf, mask: lowMask, set: set)
      else { return nil }
      total += population
    }

    let treeBase = set ? 0 : treeWordCount
    var node = group
    var level = 0
    while level < levelCount {
      let siblingStart = node - (node & 7)
      var sibling = siblingStart
      while sibling < node {
        guard let lane = unsafe summaryWord(
          treeBase: treeBase, level: level, laneIndex: sibling)
        else { return nil }
        total += Self.visiblePopulation(unsafe lane.pointee.loadSeqCst())
        sibling += 1
      }
      node /= 8
      level += 1
    }
    return total
  }

  /// Select the zero-based `rank`th bit of one polarity by descending exact
  /// subtree populations. The final group scan validates authoritative leaf
  /// words; it never trusts a summary lane alone to prove bit ownership.
  // Invariant: child indexes are formed only after width validation through
  // `summaryWord`; the bottom node names a leaf group whose leaf indexes are
  // bounded before pinned atomic leaf words are loaded.
  @_semantics("tarwin.context.any")
  private borrowing func select(_ rank: Int, set: Bool) -> Int? {
    guard rank >= 0, rank < count(set: set) else { return nil }
    let treeBase = set ? 0 : treeWordCount
    var remaining = rank
    var node = 0
    var level = levelCount - 1

    while level > 0 {
      let childLevel = level - 1
      let childWidth = Self.levelWidth(forLeafWordCount: leafWordCount, level: childLevel)
      let firstChild = node * 8
      guard firstChild < childWidth else { return nil }
      let end = min(firstChild + 8, childWidth)
      var child = firstChild
      var chosen = -1
      while child < end {
        guard let lane = unsafe summaryWord(
          treeBase: treeBase, level: childLevel, laneIndex: child, width: childWidth)
        else { return nil }
        let childPopulation = Self.visiblePopulation(unsafe lane.pointee.loadSeqCst())
        if remaining < childPopulation {
          chosen = child
          break
        }
        remaining -= childPopulation
        child += 1
      }
      guard chosen >= 0 else { return nil }
      node = chosen
      level = childLevel
    }

    return selectInLeafGroup(group: node, rank: remaining, set: set)
  }

  /// Resolve rank selection inside one bottom leaf group. At most eight
  /// authoritative leaf words are inspected regardless of bitmap width.
  // Invariant: `group` is range-checked before use, so every word index is
  // inside pinned leaf storage; every leaf load is atomic and masked to valid
  // bits, including the partial final leaf.
  @_semantics("tarwin.context.any")
  private borrowing func selectInLeafGroup(group: Int, rank: Int, set: Bool) -> Int? {
    guard group >= 0, group < leafGroupCount,
      let base = unsafe words.baseAddress
    else { return nil }
    var remaining = rank
    let firstWord = group * Self.leafWordsPerGroup
    let end = min(firstWord + Self.leafWordsPerGroup, leafWordCount)
    for wordIndex in firstWord..<end {
      let valid = validMask(wordIndex: wordIndex)
      let word = unsafe base.advanced(by: wordIndex)
      let value = unsafe word.pointee.loadSeqCst() & valid
      let matches = set ? value : (~value) & valid
      let population = matches.nonzeroBitCount
      if remaining < population {
        for offset in 0..<64 {
          if matches & (UInt64(1) << UInt64(offset)) != 0 {
            if remaining == 0 {
              let bit = wordIndex * 64 + offset
              return bit < bitCount ? bit : nil
            }
            remaining -= 1
          }
        }
        return nil
      }
      remaining -= population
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
          let setPopulation = value.nonzeroBitCount
          count += UInt64(trackingSet ? setPopulation : valid.nonzeroBitCount - setPopulation)
        }
        writeInitialLane(treeBase: treeBase, level: 0, laneIndex: group, value: count)
      }

      var level = 1
      while level < levelCount {
        let laneCount = Self.levelWidth(forLeafWordCount: leafWordCount, level: level)
        let childWidth = Self.levelWidth(forLeafWordCount: leafWordCount, level: level - 1)
        for laneIndex in 0..<laneCount {
          var population = UInt64(0)
          let firstChild = laneIndex * 8
          let end = min(firstChild + 8, childWidth)
          for childLane in firstChild..<end {
            guard let child = unsafe summaryWord(
              treeBase: treeBase, level: level - 1, laneIndex: childLane)
            else { return }
            population += unsafe child.pointee.loadSeqCst()
          }
          writeInitialLane(
            treeBase: treeBase, level: level, laneIndex: laneIndex, value: population)
        }
        level += 1
      }
    }
  }

  /// Validate both summary trees against the authoritative leaf words.
  ///
  /// This is a quiescent diagnostic, not a concurrent snapshot protocol: the
  /// caller must first prove no mutation is in flight. It deliberately scans
  /// the leaf storage and every lane, so it belongs in invariant tests, debug
  /// checkpoints and controlled initialization rather than a hot path. A true
  /// result means every bottom population count and every summed child count
  /// is exactly the state the leaf words contain.
  // Invariant: every lane index is range-checked by `summaryWord`; leaf word
  // indexes are bounded by `leafWordCount`, the count the initializer proved
  // fits in pinned storage. Every atomic cell is only loaded.
  @_semantics("tarwin.context.any")
  public borrowing func validate() -> Bool {
    guard let leafBase = unsafe words.baseAddress else { return false }
    for tree in 0..<2 {
      let trackingSet = tree == 0
      let treeBase = trackingSet ? 0 : treeWordCount
      for group in 0..<leafGroupCount {
        var expected = UInt64(0)
        let firstWord = group * Self.leafWordsPerGroup
        let end = min(firstWord + Self.leafWordsPerGroup, leafWordCount)
        for wordIndex in firstWord..<end {
          let valid = validMask(wordIndex: wordIndex)
          let value = unsafe leafBase.advanced(by: wordIndex).pointee.loadSeqCst() & valid
          let setPopulation = value.nonzeroBitCount
          expected += UInt64(trackingSet ? setPopulation : valid.nonzeroBitCount - setPopulation)
        }
        guard let lane = unsafe summaryWord(treeBase: treeBase, level: 0, laneIndex: group),
          unsafe lane.pointee.loadSeqCst() == expected
        else { return false }
      }

      var level = 1
      while level < levelCount {
        let laneCount = Self.levelWidth(forLeafWordCount: leafWordCount, level: level)
        let childWidth = Self.levelWidth(forLeafWordCount: leafWordCount, level: level - 1)
        for laneIndex in 0..<laneCount {
          var expected = UInt64(0)
          let firstChild = laneIndex * 8
          let end = min(firstChild + 8, childWidth)
          for childLane in firstChild..<end {
            guard let child = unsafe summaryWord(
              treeBase: treeBase, level: level - 1, laneIndex: childLane)
            else { return false }
            expected += unsafe child.pointee.loadSeqCst()
          }
          guard let lane = unsafe summaryWord(
            treeBase: treeBase, level: level, laneIndex: laneIndex),
            unsafe lane.pointee.loadSeqCst() == expected
          else { return false }
        }
        level += 1
      }
    }
    return true
  }

  /// Write one lane during single-threaded formation.
  // Invariant: formation is single-threaded and `summaryWord` has already
  // validated the lane inside pinned summary storage.
  @_semantics("tarwin.context.any")
  private func writeInitialLane(treeBase: Int, level: Int, laneIndex: Int, value: UInt64) {
    guard let lane = unsafe summaryWord(treeBase: treeBase, level: level, laneIndex: laneIndex)
    else { return }
    unsafe lane.pointee.storeSeqCst(value)
  }

  /// Resolve the atomic word of one summary lane after checking it against
  /// the fixed level width. Each lane occupies one machine word.
  // Invariant: the width calculation is exactly the storage layout validated
  // by the initializer, so a successful result stays inside `summary`.
  @_semantics("tarwin.context.any")
  private borrowing func summaryWord(
    treeBase: Int, level: Int, laneIndex: Int
  ) -> UnsafeMutablePointer<KernelAtomicUInt64>? {
    guard level >= 0, level < levelCount else { return nil }
    return unsafe summaryWord(
      treeBase: treeBase, level: level, laneIndex: laneIndex,
      width: Self.levelWidth(forLeafWordCount: leafWordCount, level: level))
  }

  /// Resolve a lane whose width the caller has already computed while
  /// walking the tree. Selection uses this to keep layout recurrence work out
  /// of every sibling probe; the checked width remains exactly the width used
  /// to size the level.
  // Invariant: the width is the fixed layout width for `level`; the offset
  // and lane index therefore stay inside the pinned summary buffer.
  @_semantics("tarwin.context.any")
  private borrowing func summaryWord(
    treeBase: Int, level: Int, laneIndex: Int, width: Int
  ) -> UnsafeMutablePointer<KernelAtomicUInt64>? {
    guard level >= 0, level < levelCount,
      laneIndex >= 0, laneIndex < width,
      let base = unsafe summary.baseAddress
    else { return nil }
    return unsafe base.advanced(by: treeBase + levelOffset(level) + laneIndex)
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
    roundedUp(leafWordCount, by: leafWordsPerGroup)
  }

  @_semantics("tarwin.context.any")
  private static func levelWidth(forLeafWordCount leafWordCount: Int, level: Int) -> Int {
    // Repeatedly rounding up by the same power-of-two fanout is the same as
    // one rounded division by that power: ceil(ceil(n/8)/8) == ceil(n/64),
    // and so on. Keeping one division here matters because mutation repairs
    // resolve a lane through this calculation at every level.
    var divisor = 1
    for _ in 0..<level { divisor *= 8 }
    return roundedUp(bottomWidth(forLeafWordCount: leafWordCount), by: divisor)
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
