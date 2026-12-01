import Builtin

/// One atomic page word implemented directly with compiler atomics. Keeping
/// it inside this module preserves TarwinRandomCore's freestanding use in
/// user images without depending on kernel-core infrastructure.
@_rawLayout(like: UInt64)
private struct GenerationAtomicUInt64: ~Copyable, @unchecked Sendable {
  @_semantics("tarwin.context.any")
  init(_ initialValue: UInt64) {
    unsafe UnsafeMutablePointer<UInt64>(Builtin.addressOfRawLayout(self)).initialize(
      to: initialValue)
  }

  @_semantics("tarwin.context.any")
  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  @_semantics("tarwin.context.any")
  borrowing func loadSeqCst() -> UInt64 {
    UInt64(Builtin.atomicload_seqcst_Int64(rawAddress()))
  }

  @_semantics("tarwin.context.any")
  borrowing func storeSeqCst(_ desired: UInt64) {
    Builtin.atomicstore_seqcst_Int64(rawAddress(), desired._value)
  }
}

// The read-only generation page of Tarwin.md section 10.4, row "Random"
// (TW-042). The kernel publishes the virtual-machine generation through it;
// every process maps the page read-only and checks a per-thread random
// stream against it before each draw. The wire is four little-endian atomic
// 64-bit words at the start of one page: sequence, version header and the
// generation's low and high words. The sequence is zero before the first
// publication, odd while one replacement is open and even and nonzero when
// the other words are complete.
//
// Both generation words zero mean physical hardware. Every other pair is one
// machine generation; provenance is deliberately not represented because a
// process needs only the identity that invalidates its per-thread stream.
// The private Random.fill trap supplies the same pair with the seed it
// copies out, so seed and page are compared as one generation identity.

/// Layout of the four published words. They are atomic machine words, never
/// Swift aggregate layout, and the page carries no other meaning.
public enum RandomGenerationPageLayout {
  public static let sequence = 0
  public static let header = 1
  public static let low = 2
  public static let high = 3
  public static let wordCount = 4
  public static let version: UInt64 = 0x314e_4547_0000_0000

  /// Whether `bytes` is exactly one whole 4 KiB or 16 KiB page at its own
  /// natural alignment. Those are the two page sizes Tarwin address-space
  /// compositions use; anything else cannot be the shared page.
  @_semantics("tarwin.context.any")
  public static func suitablePage(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard let base = bytes.baseAddress, bytes.count == 4096 || bytes.count == 16_384
    else { return false }
    return UInt(bitPattern: base) % UInt(bytes.count) == 0
  }
}

/// The kernel end of one generation page. One serialized owner keeps this
/// writer while the page is mapped to processes; readers may run on every
/// CPU. The owner keeps the page pinned in ordinary coherent memory, mapped
/// read-write only to the kernel and read-only to user processes.
///
/// Replacement is two explicit operations. A virtual-machine restore first
/// invalidates the old generation before fresh entropy can exist or the next
/// generation is known; `publish` completes exactly one replacement. The
/// separate operations keep the whole restored window visible as no answer
/// rather than as a short-lived wrong generation.
public struct RandomGenerationPageWriter: ~Copyable {
  private let words: UnsafeMutablePointer<GenerationAtomicUInt64>

  /// Initialize `freshPage` as a generation page. Nil unless it is a whole
  /// naturally aligned 4 KiB or 16 KiB page. The caller gives the page to
  /// this writer exclusively until every user mapping is gone.
  @_semantics("tarwin.context.any")
  public init?(freshPage: UnsafeMutableRawBufferPointer) {
    guard RandomGenerationPageLayout.suitablePage(UnsafeRawBufferPointer(freshPage)),
      let base = freshPage.baseAddress
    else { return nil }
    freshPage.initializeMemory(as: UInt8.self, repeating: 0)
    words = base.bindMemory(
      to: GenerationAtomicUInt64.self, capacity: RandomGenerationPageLayout.wordCount)
    for index in 0..<RandomGenerationPageLayout.wordCount {
      (words + index).initialize(to: GenerationAtomicUInt64(0))
    }
  }

  /// Make every current reader answer no generation until one publication
  /// completes. False when a replacement is already open or the sequence has
  /// reached the point where one more replacement could not finish; in the
  /// latter case the page remains at its last complete even publication.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func invalidate() -> Bool {
    let sequence = words[RandomGenerationPageLayout.sequence].loadSeqCst()
    guard sequence & 1 == 0, sequence < UInt64.max - 1 else { return false }
    words[RandomGenerationPageLayout.sequence].storeSeqCst(sequence + 1)
    return true
  }

  /// Complete one replacement opened by `invalidate`. Both words zero are
  /// physical hardware; every other pair is one machine generation. False
  /// when no replacement is open or the odd sequence has no following even
  /// state. An exhausted page stays odd, failing closed rather than wrapping
  /// into a generation identity already used.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func publish(low: UInt64, high: UInt64) -> Bool {
    let sequence = words[RandomGenerationPageLayout.sequence].loadSeqCst()
    guard sequence & 1 != 0, sequence < UInt64.max else { return false }
    words[RandomGenerationPageLayout.header].storeSeqCst(RandomGenerationPageLayout.version)
    words[RandomGenerationPageLayout.low].storeSeqCst(low)
    words[RandomGenerationPageLayout.high].storeSeqCst(high)
    words[RandomGenerationPageLayout.sequence].storeSeqCst(sequence + 1)
    return true
  }

  /// Complete one replacement with the generation identity the kernel
  /// trusts. Physical hardware publishes two zero words; virtual-machine and
  /// fixed-debug generations publish their identity words. An unavailable
  /// identity changes nothing.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func publish(generation: RandomEpoch) -> Bool {
    guard generation.available else { return false }
    let wire = generation.wireWords
    return publish(low: wire.low, high: wire.high)
  }

  /// Invalidate the old generation and publish its already known replacement.
  /// Readers can observe no answer between the two ordered steps. Snapshot
  /// restore uses the separate operations instead because the replacement is
  /// not safe to use before fresh entropy has been mixed.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func replace(low: UInt64, high: UInt64) -> Bool {
    invalidate() && publish(low: low, high: high)
  }

  /// Replace the publication with an available generation identity.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func replace(with generation: RandomEpoch) -> Bool {
    guard generation.available else { return false }
    return invalidate() && publish(generation: generation)
  }

  deinit {
    words.deinitialize(count: RandomGenerationPageLayout.wordCount)
  }
}

/// A read-only view of this process's generation page. The reader performs
/// one bounded coherent read; persistent replacement or a malformed page is
/// no answer, never a mixture of two generations or a spin without bound.
public struct RandomGenerationPageReader {
  private let words: UnsafePointer<GenerationAtomicUInt64>

  /// Where the kernel maps the page: the shared page that follows the time
  /// page in the region at the top of the user range. The baseline layout
  /// uses 47 bits; wider 56-bit user ranges use the same region position in
  /// their wider space. Other widths are not a Tarwin user address-space
  /// layout and fail closed.
  @_semantics("tarwin.context.any")
  public static func address(userRangeBits: UInt64, pageSize: UInt64) -> UInt64? {
    guard userRangeBits == 47 || userRangeBits == 56,
      pageSize == 4096 || pageSize == 16_384
    else { return nil }
    return (UInt64(1) << userRangeBits) - (UInt64(1) << 36) + pageSize
  }

  /// Nil unless `page` is exactly one naturally aligned 4 KiB or 16 KiB
  /// page whose four first words the writer initialized as atomics.
  @_semantics("tarwin.context.any")
  public init?(page: UnsafeRawBufferPointer) {
    guard RandomGenerationPageLayout.suitablePage(page), let base = page.baseAddress
    else { return nil }
    words = base.assumingMemoryBound(to: GenerationAtomicUInt64.self)
  }

  /// The generation identity published now. Physical hardware is `.physical`;
  /// every nonzero identity is `.virtualMachine` because provenance is not
  /// user evidence. Nil before publication, for another version, while the
  /// page is being replaced, or when replacement persists through the whole
  /// bounded wait.
  @_semantics("tarwin.context.any")
  public func current() -> RandomEpoch? {
    for _ in 0..<64 {
      let before = words[RandomGenerationPageLayout.sequence].loadSeqCst()
      if before == 0 { return nil }
      if before & 1 != 0 { continue }
      let header = words[RandomGenerationPageLayout.header].loadSeqCst()
      let low = words[RandomGenerationPageLayout.low].loadSeqCst()
      let high = words[RandomGenerationPageLayout.high].loadSeqCst()
      guard before == words[RandomGenerationPageLayout.sequence].loadSeqCst()
      else { continue }
      guard header == RandomGenerationPageLayout.version else { return nil }
      return low | high == 0 ? .physical : .virtualMachine(low: low, high: high)
    }
    return nil
  }
}
