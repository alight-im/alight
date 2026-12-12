import KCore
import TarwinMM

// Swap transfer composition in depth (decision RC-018). tarwin-mm owns the
// cryptographic frame operation; this package owns the fixed-stride file
// geometry. The join is small but security-critical: ciphertext occupies a
// whole stride while authentication and decryption operate on exactly the
// compressed byte count, a compressed block is published before its owners
// are retargeted, and a swapped frame decompresses only after authentication.
// Keeping those rules here gives every composition one implementation rather
// than three subtly different closure bodies.

/// The writable backing window of one swap slot: exactly one fixed-stride
/// slot inside the swap-file image. The caller keeps the backing pinned and
/// disjoint for the whole write; the TRFS pager is responsible for the file
/// extents this image represents.
// Invariant: the backing buffer is the caller's storage, valid for its count
// for the duration of the call. The returned window is inside it because the
// offset and stride are checked against that count before the pointer is
// formed.
public func swapSlotWriteWindow(
  backing: UnsafeMutableBufferPointer<UInt8>, geometry: SwapFileGeometry, slot: UInt64
) -> UnsafeMutableBufferPointer<UInt8>? {
  guard let offset = geometry.offset(ofSlot: slot),
    offset <= UInt64(backing.count),
    geometry.stride <= UInt64(backing.count) - offset,
    let base = backing.baseAddress
  else { return nil }
  return unsafe UnsafeMutableBufferPointer(
    start: base + Int(offset), count: Int(geometry.stride))
}

/// The ciphertext input window of one occupied slot: exactly the publication's
/// compressed byte count inside the fixed stride. `swapReadFrame` requires
/// that exact count; handing it the whole stride would make trailing unused
/// bytes part of the authenticated ciphertext and every read would fail.
// Invariant: the backing buffer is the caller's storage, valid for its count
// for the duration of the call. The returned window is inside it because the
// offset and byte count are checked against that count before the pointer is
// formed.
public func swapSlotReadWindow(
  backing: UnsafeRawBufferPointer, geometry: SwapFileGeometry, slot: UInt64,
  compressedBytes: Int
) -> UnsafeRawBufferPointer? {
  guard compressedBytes > 0,
    UInt64(compressedBytes) <= geometry.stride,
    let offset = geometry.offset(ofSlot: slot),
    offset <= UInt64(backing.count),
    UInt64(compressedBytes) <= UInt64(backing.count) - offset,
    let base = backing.baseAddress
  else { return nil }
  return unsafe UnsafeRawBufferPointer(start: base + Int(offset), count: compressedBytes)
}

/// Durable evidence of one published swap frame. The object-memory
/// composition uses the slot to retarget owners; the other fields are the
/// exact metadata the publication was created from, so an abort cannot be
/// accidentally applied to a different frame after slot reuse.
public struct SwapPublication: Equatable, Sendable {
  public let slot: Int
  /// The ledger's per-boot publication nonce. Slot numbers are reusable;
  /// this never is, so transaction completion and abort cannot mistake a
  /// later frame in a recycled slot for the frame they published.
  public let nonce: UInt64
  public let compressedBytes: Int
  public let logicalBytes: Int
  public let tagged: Bool
  public let codec: CompressedCodec

  public init(
    slot: Int, nonce: UInt64, compressedBytes: Int, logicalBytes: Int, tagged: Bool,
    codec: CompressedCodec
  ) {
    self.slot = slot
    self.nonce = nonce
    self.compressedBytes = compressedBytes
    self.logicalBytes = logicalBytes
    self.tagged = tagged
    self.codec = codec
  }
}

/// Commit one already copied compressed frame to swap backing and answer
/// the ledger slot it was published in, or nil when encryption, backing or
/// ledger space refused the write. Implementations are composition ports:
/// the fixed memory-image form encrypts through `swapWriteFrame`, while the
/// TRFS form encrypts into its pinned staging slot and commits that slot to
/// the reserved extent before returning. A non-nil answer must mean the
/// ciphertext is complete in durable backing and the ledger holds exactly
/// the metadata arguments; returning early with bytes only staged is a
/// correctness violation because the next frame may reuse that staging.
/// `publishCompressedPageToStagedSwap` is the canonical implementation of
/// that staged ordering; a backing composition's publisher is only the port
/// binding its pinned staging and durable-commit operation to it.
public typealias SwapSlotPublisher = (
  _ compressed: UnsafeRawBufferPointer,
  _ logicalBytes: Int,
  _ tagged: Bool,
  _ codec: CompressedCodec,
  _ ledger: inout SwapLedger,
  _ key: borrowing BootSwapKey,
  _ nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> Int?

/// Commit one encrypted staged frame into durable swap backing. The
/// ciphertext is exactly `publication.compressedBytes` bytes of the pinned
/// staging slot, already authenticated and sealed in the ledger. True is
/// durable completion evidence: after it, power loss may expose the frame in
/// the backing the commit names, but never a partially committed frame. False
/// means no owner may ever retarget to the slot; the publication transaction
/// retires that tentative ledger slot and leaves the compressed source as the
/// only copy. The commit runs under the memory composition's serialization
/// and must not mutate the ledger itself.
public typealias SwapStagedFrameCommitter = (
  _ publication: SwapPublication,
  _ ciphertext: UnsafeRawBufferPointer
) -> Bool

public enum SwapPublicationOutcome: Equatable, Sendable {
  case published(SwapPublication)
  /// The compressed reference no longer names a live block (or never did).
  case invalidCompressedReference
  /// The caller's compressed-byte scratch cannot hold the block.
  case scratchTooSmall
  /// The ledger or backing refused the encrypted publication. Nothing is
  /// published; tarwin-mm has already retired any tentative ledger slot.
  case writeFailed
}

/// Publish one live compressed block into encrypted swap without changing
/// object ownership. On success the compressed block is still intact and the
/// object-memory composition retargets every owner to `publication.slot`
/// before releasing their compressed references. That ordering is the
/// section 13.7 invariant: there is never a moment when the only copy is
/// neither compressed nor swapped. On failure nothing is published and the
/// compressed block remains the only copy, exactly as before.
///
/// `logicalBytes` and `tagged` must come from the object owner's record for
/// this block. They are part of the authenticated frame metadata; guessing
/// them from the pool would make restoration unable to reconstruct the
/// page-plus-tags geometry.
// Invariant: scratch is the caller's pinned storage for this call. The
// sub-buffer formed here is no longer than scratch because the byte count is
// checked first, and swapWriteFrame answers for the backing window it asks
// the sink for.
public func publishCompressedPageToSwap(
  segment: borrowing CompressedSegment,
  page: CompressedPage,
  logicalBytes: Int,
  tagged: Bool,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  publisher: SwapSlotPublisher,
  scratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapPublicationOutcome {
  let stored = page.storedBytes
  guard stored != 0, stored <= UInt64(scratch.count), stored <= UInt64(Int.max)
  else { return .scratchTooSmall }
  guard let codec = segment.codec(page) else { return .invalidCompressedReference }
  let count = Int(stored)
  let compressed = unsafe UnsafeMutableBufferPointer(
    start: scratch.baseAddress.unsafelyUnwrapped, count: count)
  guard unsafe segment.copyStoredBytes(page, into: compressed) else {
    return .invalidCompressedReference
  }
  guard let slot = unsafe publisher(
    UnsafeRawBufferPointer(compressed), logicalBytes, tagged, codec,
    &ledger, key, nonceScratch),
    let nonce = ledger.nonce(slot),
    let metadata = ledger.metadata(slot),
    metadata.compressedBytes == count,
    metadata.logicalBytes == logicalBytes,
    metadata.tagged == tagged,
    metadata.codec == codec
  else { return .writeFailed }
  return .published(
    SwapPublication(
      slot: slot, nonce: nonce, compressedBytes: count, logicalBytes: logicalBytes,
      tagged: tagged, codec: codec))
}

/// Publish through the fixed memory-image sink form. This is the same
/// operation as the generalized publisher above with `swapWriteFrame` as its
/// backing commitment edge; it remains the correct composition where the
/// whole swap file is pinned kernel memory. TRFS and other staged backing use
/// the generalized form so every frame is committed before its slot answer.
// Invariant: scratch and nonceScratch are the caller's pinned storage for
// this call. The backing sink contract is `swapWriteFrame`'s.
public func publishCompressedPageToSwap(
  segment: borrowing CompressedSegment,
  page: CompressedPage,
  logicalBytes: Int,
  tagged: Bool,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapPublicationOutcome {
  let stored = page.storedBytes
  guard stored != 0, stored <= UInt64(scratch.count), stored <= UInt64(Int.max)
  else { return .scratchTooSmall }
  guard let codec = segment.codec(page) else { return .invalidCompressedReference }
  let count = Int(stored)
  let compressed = unsafe UnsafeMutableBufferPointer(
    start: scratch.baseAddress.unsafelyUnwrapped, count: count)
  guard unsafe segment.copyStoredBytes(page, into: compressed) else {
    return .invalidCompressedReference
  }
  guard let slot = unsafe swapWriteFrame(
    ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(compressed),
    logicalBytes: logicalBytes, tagged: tagged, codec: codec,
    swapOutput: swapOutput, nonceScratch: nonceScratch)
  else { return .writeFailed }
  guard let nonce = ledger.nonce(slot) else { return .writeFailed }
  return .published(
    SwapPublication(
      slot: slot, nonce: nonce, compressedBytes: count, logicalBytes: logicalBytes,
      tagged: tagged, codec: codec))
}

/// Commit one already copied compressed frame through one pinned ciphertext
/// staging slot and answer its exact publication evidence. This is the
/// canonical backing edge of a staged `SwapSlotPublisher`: tarwin-mm
/// encrypts and authenticates exactly the compressed frame into staging, the
/// backing owner copies or moves that exact ciphertext into the reserved
/// swap-file extent before answering, and only a successful commit makes the
/// slot answer publication evidence. The ledger slot is allocated before
/// encryption because its nonce is part of the authenticated frame; a refused
/// commit therefore abandons that tentative publication through the exact
/// nonce-and-metadata comparison rather than deleting whatever later occupant
/// the slot number might otherwise name.
///
/// The staging buffer is ciphertext scratch owned by the serialized memory
/// composition. It is deliberately separate from the durable file image: the
/// backing owner may flush, copy or transactionally commit it without the
/// memory owner publishing a frame that is only half written. Because the
/// operation returns only after the commit answer, one staging slot is enough
/// for the serialized write-out pass; a later frame cannot overwrite bytes
/// whose commit is still outstanding. `staging` must be disjoint from
/// `compressed`, pinned for the call and at least the compressed byte count.
/// The commit receives no fixed-stride tail: trailing staging bytes are
/// unauthenticated scratch and remain untouched.
///
/// Nil is ledger, encryption, staging-capacity or durable-commit refusal.
/// The input compressed bytes remain owned by the caller in every case; a
/// false commit is capacity or durability evidence, never permission to drop
/// them.
// Invariant: compressed, staging and nonceScratch are the caller's pinned
// storage for this call and the two byte buffers are disjoint. The
// exact-count staged buffer formed here is inside staging because the byte
// count is checked first; the ciphertext window passed to `commit` is the
// same storage. `commit` upholds the durable-completion contract above.
public func writeCompressedFrameToStagedSwap(
  compressed: UnsafeRawBufferPointer,
  logicalBytes: Int,
  tagged: Bool,
  codec: CompressedCodec,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  staging: UnsafeMutableBufferPointer<UInt8>,
  commit: SwapStagedFrameCommitter
) -> SwapPublication? {
  let count = compressed.count
  guard count <= staging.count, let stagingBase = staging.baseAddress
  else { return nil }
  let staged = unsafe UnsafeMutableBufferPointer(  // Invariant: the rebased buffer is the same pinned staging allocation with a count bounded by it, so every write stays inside staging.
    start: stagingBase, count: count)
  guard let slot = unsafe swapWriteFrame(
    ledger: &ledger, key: key, compressed: compressed,
    logicalBytes: logicalBytes, tagged: tagged, codec: codec,
    swapOutput: { _ in unsafe staged }, nonceScratch: nonceScratch),
    let nonce = ledger.nonce(slot),
    let metadata = ledger.metadata(slot),
    metadata.compressedBytes == count,
    metadata.logicalBytes == logicalBytes,
    metadata.tagged == tagged,
    metadata.codec == codec
  else { return nil }
  let publication = SwapPublication(
    slot: slot, nonce: nonce, compressedBytes: count, logicalBytes: logicalBytes,
    tagged: tagged, codec: codec)
  let ciphertext = unsafe UnsafeRawBufferPointer(  // Invariant: this is the exact encrypted prefix of the pinned staging allocation just written, count-bounded as above.
    start: stagingBase, count: count)
  guard unsafe commit(publication, ciphertext) else {
    // The only correct recovery is retirement of the exact tentative
    // publication. If composition corruption makes even that comparison
    // refuse, keep the slot unused-but-active rather than risking retirement
    // of a different frame after slot reuse.
    _ = abandonSwapPublication(ledger: &ledger, publication: publication)
    return nil
  }
  return publication
}

/// Publish one live compressed block through the staged backing edge. The
/// result and failure ownership are exactly those of
/// `publishCompressedPageToSwap`: `.scratchTooSmall` or
/// `.invalidCompressedReference` touch neither ledger nor backing, and
/// `.writeFailed` leaves the compressed block as the only copy. A false
/// commit is capacity or durability evidence, never permission to drop that
/// block; it can be retried as an ordinary candidate by a later pass.
// Invariant: as for `writeCompressedFrameToStagedSwap`; scratch is the
// caller's pinned compressed-byte copy storage for this call and is disjoint
// from staging.
public func publishCompressedPageToStagedSwap(
  segment: borrowing CompressedSegment,
  page: CompressedPage,
  logicalBytes: Int,
  tagged: Bool,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  staging: UnsafeMutableBufferPointer<UInt8>,
  commit: SwapStagedFrameCommitter,
  scratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapPublicationOutcome {
  let stored = page.storedBytes
  guard stored != 0, stored <= UInt64(scratch.count), stored <= UInt64(Int.max)
  else { return .scratchTooSmall }
  guard let codec = segment.codec(page) else { return .invalidCompressedReference }
  let count = Int(stored)
  let compressed = unsafe UnsafeMutableBufferPointer(
    start: scratch.baseAddress.unsafelyUnwrapped, count: count)
  guard unsafe segment.copyStoredBytes(page, into: compressed) else {
    return .invalidCompressedReference
  }
  guard let publication = unsafe writeCompressedFrameToStagedSwap(
    compressed: UnsafeRawBufferPointer(compressed), logicalBytes: logicalBytes,
    tagged: tagged, codec: codec, ledger: &ledger, key: key,
    nonceScratch: nonceScratch, staging: staging, commit: commit)
  else { return .writeFailed }
  return .published(publication)
}

/// Abort a publication whose owners were never retargeted. This is valid
/// only in the publication transaction's failure path: once any owner names
/// the slot, retiring it would destroy memory. The exact metadata comparison
/// refuses to retire a different frame after slot reuse.
public func abandonSwapPublication(
  ledger: inout SwapLedger, publication: SwapPublication
) -> Bool {
  guard let metadata = ledger.metadata(publication.slot),
    ledger.nonce(publication.slot) == publication.nonce,
    metadata.compressedBytes == publication.compressedBytes,
    metadata.logicalBytes == publication.logicalBytes,
    metadata.tagged == publication.tagged,
    metadata.codec == publication.codec
  else { return false }
  return ledger.retire(publication.slot)
}

@safe
private struct SwapScratchBytes: ByteBuffer {
  let bytes: UnsafeMutableBufferPointer<UInt8>

  // Invariant: the buffer is the caller's scratch for the duration of the
  // operation, and all callers use offsets below the logical count they
  // proved against that buffer's count.
  func byteCount() -> UInt64 { unsafe UInt64(bytes.count) }
  // Invariant: the buffer is the caller's scratch for the duration of the
  // operation, and all callers use offsets below the logical count they
  // proved against that buffer's count.
  func byteAt(_ offset: UInt64) -> UInt8 { unsafe bytes[Int(offset)] }
  // Invariant: the buffer is the caller's scratch for the duration of the
  // operation, and all callers use offsets below the logical count they
  // proved against that buffer's count.
  mutating func putByte(_ offset: UInt64, value: UInt8) {
    unsafe bytes[Int(offset)] = value
  }
}

public struct RestoredSwapFrame: Equatable, Sendable {
  public let logicalBytes: Int
  public let tagged: Bool
  public let codec: CompressedCodec

  public init(logicalBytes: Int, tagged: Bool, codec: CompressedCodec) {
    self.logicalBytes = logicalBytes
    self.tagged = tagged
    self.codec = codec
  }
}

public enum SwapRestoreOutcome: Equatable, Sendable {
  case restored(RestoredSwapFrame)
  /// Ledger metadata, the ciphertext extent, scratch or the logical output
  /// frame do not form one exact frame.
  case invalidGeometry
  /// The slot is absent, authentication failed, or decryption could not run.
  /// Authentication deliberately precedes every plaintext byte.
  case unreadableOrTampered
  /// The authenticated compressed representation does not decode to its
  /// authenticated logical size.
  case decompressionFailed
}

/// Restore one swapped frame into a resident logical frame for the fault
/// path. The slot is *not* retired: the caller installs the frame and only
/// then retires the slot, so decompression or translation-installation
/// failure never loses the only copy. Memory tags are not special-cased —
/// section 13.11 makes them part of the compressed logical frame, so they
/// are decrypted and decompressed with their page exactly as section 13.6
/// requires.
public func restoreSwappedFrame<D: ByteBuffer>(
  ledger: borrowing SwapLedger,
  key: borrowing BootSwapKey,
  slot: Int,
  swapInput: UnsafeRawBufferPointer,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  logicalOutput: inout D,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapRestoreOutcome {
  guard let metadata = ledger.metadata(slot),
    metadata.compressedBytes == swapInput.count,
    swapInput.count <= compressedScratch.count,
    logicalOutput.byteCount() == UInt64(metadata.logicalBytes),
    let scratchBase = compressedScratch.baseAddress
  else { return .invalidGeometry }
  // The composition's scratch is pinned at frame stride, while the
  // cryptographic primitive intentionally authenticates exactly the
  // publication's compressed count. Form the exact prefix here rather than
  // forcing every fault path to re-slice its fixed scratch.
  let cipherOut = unsafe UnsafeMutableBufferPointer(  // Invariant: the rebased buffer is the same pinned scratch allocation with a count bounded by it, so every write stays inside the scratch.
    start: scratchBase, count: swapInput.count)
  guard let read = unsafe swapReadFrame(  // Invariant: the ledger, key, scratch and nonce storage passed are the pinned swap transfer allocations, alive for the read.
    ledger: ledger, key: key, slot: slot, swapInput: swapInput,
    output: cipherOut, nonceScratch: nonceScratch)
  else { return .unreadableOrTampered }
  let compressed = unsafe SwapScratchBytes(bytes: cipherOut)  // Invariant: the bytes wrap exactly the cipher output scratch just written, count-bounded by the same pinned allocation.
  let logical = UInt64(read.logicalBytes)
  let decoded: Bool
  switch read.codec {
  case .lz4Reclaim:
    decoded = decompressPage(
      compressed, stored: UInt64(swapInput.count), output: &logicalOutput,
      logical: logical)
  case .zstdLevel1Background:
    decoded = zstdDecompress(
      compressed, stored: UInt64(swapInput.count), output: &logicalOutput,
      logical: logical)
  }
  guard decoded else { return .decompressionFailed }
  return .restored(
    RestoredSwapFrame(
      logicalBytes: read.logicalBytes, tagged: read.tagged, codec: read.codec))
}

/// Release one owner's reference after its restored frame has been installed
/// resident or republished compressed. Reading deliberately leaves the slot
/// active; this wrapper is the transaction's explicit second half rather than
/// an incidental ledger operation beside it. Clone-shared frames stay backed
/// by the slot until the ledger's final reference is released.
public func releaseSwapSlotAfterRestore(ledger: inout SwapLedger, slot: Int) -> Bool {
  return ledger.retire(slot)
}
