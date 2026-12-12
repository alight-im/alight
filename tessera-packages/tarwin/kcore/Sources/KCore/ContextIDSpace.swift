/// Bounded translation-context identity space (aarch64/rv64 ASID, x64 PCID).
///
/// Allocation is lowest-free-first over caller-owned bitmap storage indexed by
/// a caller-owned `FixedSummaryBitset` summary. The index makes allocation,
/// population and release repair cost the height of the fixed 64-way
/// summary tree rather than the machine's identity width. Reuse is exact only
/// because freeing a context requires the composition to have already
/// invalidated every translation of the retired identity first — that
/// invalidation is composition work, never implied by releasing here.
///
/// Hardware widths are boot inputs because they are fixed for the machine:
/// aarch64 ASID 8 or 16 bits by TCR.AS, rv64 ASID up to 16 bits, x64 PCID
/// 12 bits. The logical capacity need not be a multiple of 64. Bits after
/// `capacity` in the final leaf word are permanently marked allocated inside
/// the bitmap so they can never be selected; they are excluded from
/// `activeCount` and from every public identity query.
@safe
public struct ContextIDSpace: ~Copyable {
  private var allocated: FixedSummaryBitset
  public let capacity: Int
  private let paddingCount: Int

  /// Number of leaf bitmap words a space of `capacity` identities pins,
  /// or zero when `capacity` is outside the supported identity space.
  @_semantics("tarwin.context.any")
  public static func bitWordCount(forCapacity capacity: Int) -> Int {
    guard capacity > 0, capacity <= 65536 else { return 0 }
    return (capacity - 1) / 64 + 1
  }

  /// Number of summary words a space of `capacity` identities pins, or zero
  /// when `capacity` is outside the supported identity space. The summary may
  /// be larger than this minimum when the caller naturally owns a
  /// rounded allocation; the leading words required by the fixed layout are
  /// the logical format.
  @_semantics("tarwin.context.any")
  public static func summaryWordCount(forCapacity capacity: Int) -> Int {
    FixedSummaryBitset.summaryWords(
      forLeafWords: bitWordCount(forCapacity: capacity))
  }

  /// Pin exact leaf storage and at least the required summary storage for the
  /// space's lifetime. Both are zero-formatted and the summary is built before
  /// the space can be published. Later mutation is only through this value.
  /// The bitmap and summary buffers must not overlap. Zero, negative and
  /// wider-than-16-bit logical capacities are geometry errors and are refused.
  ///
  /// Leaf storage is exact so foreign bits cannot become hidden identity
  /// state. Spare summary words are outside the logical format, exactly as in
  /// `FixedSummaryBitset`.
  // Invariant: The caller of this `@unsafe` initializer vouches that both
  // buffers are disjoint, pinned for the space's lifetime and used by nothing
  // else. Their sizes are checked before the bitset view is formed; padding
  // bits written below are inside the exact leaf extent because `wordCapacity`
  // is `bitWordCount(forCapacity:) * 64`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    bits: UnsafeMutableBufferPointer<UInt64>,
    summary: UnsafeMutableBufferPointer<UInt64>,
    capacity: Int
  ) {
    guard capacity > 0, capacity <= 65536 else { return nil }
    let leafWords = Self.bitWordCount(forCapacity: capacity)
    guard bits.count == leafWords,
      summary.count >= Self.summaryWordCount(forCapacity: capacity),
      let allocated = unsafe FixedSummaryBitset(words: bits, summary: summary)
    else { return nil }

    self.allocated = allocated
    self.capacity = capacity
    let wordCapacity = leafWords * 64
    self.paddingCount = wordCapacity - capacity
    if paddingCount != 0 {
      for bit in capacity..<wordCapacity {
        // These bits are in the bitset's word-granular capacity because
        // `wordCapacity` is exactly its leaf width; therefore the mutation
        // cannot be geometry-refused. Keeping no failure edge after the
        // noncopyable bitset is initialized also keeps initialization exact.
        _ = self.allocated.set(bit)
      }
    }
  }

  /// Pin exact leaf storage whose bits below `capacity` already carry initial
  /// ownership, and build the summary from those authoritative leaves in one
  /// explicitly linear formation pass. This is the boot-memory or deserialized
  /// state form: it avoids zeroing valid state and then paying one indexed
  /// mutation for every bit merely to recreate the same ownership. Bits at or
  /// above `capacity` in the final leaf are padding rather than ownership and
  /// are forced allocated before publication exactly as in the zeroing form.
  /// The same pinning, disjointness, capacity-domain and exclusivity rules
  /// apply as in the zeroing form.
  // Invariant: The caller of this `@unsafe` initializer vouches that both
  // buffers are disjoint, pinned for the space's lifetime and used by nothing
  // else. Their sizes are checked first; the bitset reads and writes only the
  // exact leaf extent and validated summary extent, and the padding writes are
  // inside the final leaf because `wordCapacity` is its bit width.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    preservingBits bits: UnsafeMutableBufferPointer<UInt64>,
    summary: UnsafeMutableBufferPointer<UInt64>,
    capacity: Int
  ) {
    guard capacity > 0, capacity <= 65536 else { return nil }
    let leafWords = Self.bitWordCount(forCapacity: capacity)
    guard bits.count == leafWords,
      summary.count >= Self.summaryWordCount(forCapacity: capacity),
      let allocated = unsafe FixedSummaryBitset(preservingWords: bits, summary: summary)
    else { return nil }

    self.allocated = allocated
    self.capacity = capacity
    let wordCapacity = leafWords * 64
    self.paddingCount = wordCapacity - capacity
    if paddingCount != 0 {
      for bit in capacity..<wordCapacity {
        // These bits are in the bitset's word-granular capacity because
        // `wordCapacity` is exactly its leaf width; therefore the mutation
        // cannot be geometry-refused. Keeping no failure edge after the
        // noncopyable bitset is initialized also keeps initialization exact.
        _ = self.allocated.set(bit)
      }
    }
  }

  /// Reserve one presently free identity without allocating every lower
  /// identity first. This is explicit formation/policy state for identities a
  /// machine or composition does not hand out; ordinary allocation remains
  /// lowest-free-first over whatever bits remain clear. Reserving a live or
  /// out-of-capacity identity is refused without changing state.
  @_semantics("tarwin.context.any")
  public mutating func reserve(_ id: UInt16) -> Bool {
    let bit = Int(id)
    guard bit < capacity, !allocated.contains(bit) else { return false }
    return allocated.set(bit)
  }

  /// Exact number of live identities. Padding bits permanently marked in the
  /// final leaf are initialization geometry, never live identities, so they
  /// are subtracted once rather than counted by scanning the bitmap.
  @_semantics("tarwin.context.any")
  public var activeCount: Int {
    allocated.count() - paddingCount
  }

  /// Allocate the lowest free identity, or nil at exact capacity exhaustion.
  /// The summary tree selects the first leaf with a clear bit without scanning
  /// full leaves; padding is already marked allocated and cannot be selected.
  @_semantics("tarwin.context.any")
  public mutating func allocate() -> UInt16? {
    guard let bit = allocated.firstClear(), bit < capacity,
      bit <= Int(UInt16.max)
    else { return nil }
    guard allocated.set(bit) else { return nil }
    return UInt16(bit)
  }

  /// Release one live identity. Out-of-capacity identities and double release
  /// are refused without changing the allocation state.
  @_semantics("tarwin.context.any")
  public mutating func release(_ id: UInt16) -> Bool {
    let bit = Int(id)
    guard bit < capacity, allocated.contains(bit) else { return false }
    return allocated.clear(bit)
  }

  /// Whether `id` is inside the logical capacity and currently allocated.
  @_semantics("tarwin.context.any")
  public func contains(_ id: UInt16) -> Bool {
    let bit = Int(id)
    guard bit < capacity else { return false }
    return allocated.contains(bit)
  }

  /// Validate the selection and population indexes against the authoritative
  /// leaf bits. This is a quiescent debug/invariant scan, not a hot-path
  /// operation; callers serialize it with every mutation exactly as they
  /// serialize the space itself.
  @_semantics("tarwin.context.any")
  public func validate() -> Bool {
    guard allocated.validate() else { return false }
    let wordCapacity = Self.bitWordCount(forCapacity: capacity) * 64
    for bit in capacity..<wordCapacity where !allocated.contains(bit) {
      return false
    }
    return true
  }
}
