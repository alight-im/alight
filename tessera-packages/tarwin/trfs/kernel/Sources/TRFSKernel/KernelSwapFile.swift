import KCore
import TRFS
import TarwinMM
import TarwinMMReclaim

// Kernel swap-file composition over TRFS (Tarwin section 13.7 and decisions
// RC-008 to RC-010). TarwinMMReclaim owns slot policy and the compressed
// pool's victim ordering; TRFS owns the reserved extent and its media writes.
// The join here is deliberately not the memory-image `SwapFrameSink` shape:
// a TRFS slot is sector backing behind one pinned staging buffer, so every
// encrypted frame must reach its extent before the next publication can use
// that buffer. Committing after a batch would overwrite earlier ciphertext;
// treating the staging buffer as a whole in-memory file would either pin as
// much memory as swap or share one slot across every frame.

/// One bounded swap write-out batch over TRFS backing. The fields and cursor
/// rules are those of TarwinMMReclaim's batch report; the publication records
/// remain non-destructive evidence for the object-owner retargeting
/// transaction. Counts are candidate blocks, not bytes.
public struct KernelTrfsSwapBatchReport {
  public var attempted: UInt32 = 0
  public var published: UInt32 = 0
  public var skippedInvalid: UInt32 = 0
  public var writeFailed = false
  public var exhaustedCandidates = false
  public var ciphertextBytes: UInt64 = 0

  private var publications = InlineArray<32, SwapBatchPublication?>(repeating: nil)
  public private(set) var publicationCount = 0

  public init() {}

  mutating func notePublication(
    source: CompressedPage, sourceReferences: UInt32, publication: SwapPublication
  ) {
    guard publicationCount < 32 else { return }
    publications[publicationCount] = SwapBatchPublication(
      source: source, sourceReferences: sourceReferences, publication: publication)
    publicationCount += 1
    ciphertextBytes += UInt64(publication.compressedBytes)
  }

  /// Publication `index` in batch commit order, or nil outside
  /// `0..<publicationCount`.
  public func publication(_ index: Int) -> SwapBatchPublication? {
    guard index >= 0 && index < publicationCount else { return nil }
    return publications[index]
  }
}

/// Execute one bounded write-out pass over the compressed pool's cold index,
/// publishing every accepted frame through `trfsSwapOut` before selecting the
/// next candidate. Selection, owner-metadata validation, the 32-report bound
/// and pass-global write-failure stop follow the memory owner's batch rules.
/// The difference is the durability edge: TRFS's single staging pin is
/// committed to the slot's reserved sectors inside each publication, so two
/// ciphertexts never occupy it at once and a media failure cannot leave a
/// report for bytes that never reached the extent.
///
/// Publication remains non-destructive. Each returned source block is still
/// compressed and each publication is live in the ledger; the object-memory
/// composition retargets owners and releases their compressed references, or
/// uses `abandonSwapPublication` before any owner consumes the slot.
// Invariant: scratch, the store's staging pin and nonceScratch are pinned
// and exclusive for this serialized pass. `stored` is checked against
// scratch before a pointer is formed, and TRFS checks its slot arithmetic
// against the reserved extent.
public func executeKernelTrfsSwapBatch<M: TrfsMedia>(
  volume: borrowing TrfsVolume<M>, store: TrfsSwapStore,
  segment: borrowing CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  metadata: SwapFrameMetadataSource,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> KernelTrfsSwapBatchReport {
  var report = KernelTrfsSwapBatchReport()
  var cursor: CompressedPage? = nil
  let limit = blocks < swapBatchExecutionLimit() ? blocks : swapBatchExecutionLimit()

  while report.attempted < limit {
    let candidate: CompressedPage?
    if let cursor {
      candidate = segment.swapCandidate(coldThreshold: coldThreshold, after: cursor)
    } else {
      candidate = segment.swapCandidate(coldThreshold: coldThreshold)
    }
    guard let candidate else {
      report.exhaustedCandidates = true
      break
    }
    cursor = candidate
    report.attempted += 1

    guard let frameMetadata = metadata(candidate),
      let sourceReferences = segment.references(candidate), sourceReferences != 0
    else {
      report.skippedInvalid += 1
      continue
    }
    let logical4K = Int(frameBytes(4096, tagged: frameMetadata.tagged))
    let logical16K = Int(frameBytes(16384, tagged: frameMetadata.tagged))
    guard frameMetadata.logicalBytes == logical4K
      || frameMetadata.logicalBytes == logical16K
    else {
      report.skippedInvalid += 1
      continue
    }

    let stored = candidate.storedBytes
    guard stored != 0, stored <= UInt64(scratch.count), stored <= UInt64(Int.max),
      let scratchBase = scratch.baseAddress,
      let codec = segment.codec(candidate)
    else {
      report.skippedInvalid += 1
      continue
    }
    let count = Int(stored)
    let compressed = unsafe UnsafeMutableBufferPointer(start: scratchBase, count: count)
    guard unsafe segment.copyStoredBytes(candidate, into: compressed) else {
      report.skippedInvalid += 1
      continue
    }

    guard let slot = unsafe trfsSwapOut(
      volume: volume, store: store, ledger: &ledger, key: key,
      compressed: UnsafeRawBufferPointer(compressed),
      logicalBytes: frameMetadata.logicalBytes, tagged: frameMetadata.tagged,
      codec: codec, nonceScratch: nonceScratch),
      let nonce = ledger.nonce(slot)
    else {
      report.writeFailed = true
      break
    }
    report.published += 1
    report.notePublication(
      source: candidate, sourceReferences: sourceReferences,
      publication: SwapPublication(
        slot: slot, nonce: nonce, compressedBytes: count,
        logicalBytes: frameMetadata.logicalBytes, tagged: frameMetadata.tagged,
        codec: codec))
  }
  return report
}

/// True when another bounded TRFS write-out batch may have candidates: this
/// one spent its effective execution budget without reaching the cold-index
/// end and did not stop because write-out itself was unavailable. A batch
/// stopped by a full ledger must not be repeated until the swap file grows or
/// slots are retired; repeating it would only reselect the same coldest block.
public func kernelTrfsSwapBatchWorkRemains(
  _ report: KernelTrfsSwapBatchReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.writeFailed { return false }
  let effective = budget < swapBatchExecutionLimit() ? budget : swapBatchExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}

/// Result of the owner-migration half of a TRFS swap batch. Completed
/// publications remain live for their new object owners; every publication
/// after a refusal is abandoned because no owner ever named it.
public enum KernelTrfsSwapMigrationOutcome: Equatable, Sendable {
  /// Every publication was retargeted. The value is their count.
  case complete(publications: Int)
  /// The object owner's all-or-nothing migration operation refused one
  /// publication after completing earlier independent publications.
  case migrationRefused(publication: Int, completed: Int)
  /// A clone-shared publication could not receive the reference cardinality
  /// its exact compressed owner set requires.
  case referenceRetentionFailed(publication: Int, completed: Int)
  /// The ledger no longer matches the batch's exact nonce and metadata
  /// evidence. This is composition corruption, never memory pressure.
  case ledgerInconsistent(publication: Int, completed: Int)
}

/// Retire one publication no object owner consumed. `extraReferences` are
/// clone-sharing retains added by migration preparation; the original ledger
/// reference is the one `abandonSwapPublication` authenticates and drops.
private func abandonUnconsumedKernelTrfsPublication(
  ledger: inout SwapLedger, publication: SwapPublication, extraReferences: Int
) -> Bool {
  var clean = true
  var remaining = extraReferences
  while remaining > 0 {
    if !ledger.retire(publication.slot) { clean = false }
    remaining -= 1
  }
  if !abandonSwapPublication(ledger: &ledger, publication: publication) { clean = false }
  return clean
}

/// Abandon every publication from `index` onward. Publications before it are
/// already object-owned and are deliberately untouched: each compressed page
/// is an independent migration unit, so a later refusal neither rolls back
/// nor strands an earlier completed page.
private func abandonUnmigratedKernelTrfsPublications(
  report: borrowing KernelTrfsSwapBatchReport,
  from index: Int,
  firstExtraReferences: Int,
  ledger: inout SwapLedger
) -> Bool {
  var clean = true
  var current = index
  while current < report.publicationCount {
    guard let evidence = report.publication(current) else { return false }
    let extras = current == index ? firstExtraReferences : 0
    if !abandonUnconsumedKernelTrfsPublication(
      ledger: &ledger, publication: evidence.publication, extraReferences: extras)
    { clean = false }
    current += 1
  }
  return clean
}

/// Complete the owner-migration transaction of a non-destructive TRFS write-
/// out batch. Publications are handled in commit order. Before a clone-shared
/// publication is exposed to its owners, the ledger is retained to exactly the
/// compressed block's validated reference cardinality; `retarget` then moves
/// every owner and drops the compressed references as one all-or-nothing
/// object-memory operation. A false return is therefore meaningful only when
/// the operation consumed no owner of that publication, the same precondition
/// the memory owner's validation-before-mutation algorithm establishes.
///
/// A refusal is not a batch-wide rollback: earlier pages already have owners
/// and remain correct, the refused page remains compressed, and every later
/// unconsumed publication is retired with exact nonce/metadata evidence so
/// its slot can be reused. Inconsistent evidence is reported separately
/// because continuing to retire by slot alone could destroy a newer frame.
public func completeKernelTrfsSwapBatchMigration(
  report: borrowing KernelTrfsSwapBatchReport,
  ledger: inout SwapLedger,
  retarget: (SwapBatchPublication) -> Bool
) -> KernelTrfsSwapMigrationOutcome {
  var completed = 0
  var index = 0
  while index < report.publicationCount {
    guard let evidence = report.publication(index) else {
      return .ledgerInconsistent(publication: index, completed: completed)
    }
    var extraReferences = 0
    while UInt32(extraReferences + 1) < evidence.sourceReferences {
      guard ledger.retainSlot(evidence.publication.slot) else {
        let clean = abandonUnmigratedKernelTrfsPublications(
          report: report, from: index, firstExtraReferences: extraReferences, ledger: &ledger)
        return clean
          ? .referenceRetentionFailed(publication: index, completed: completed)
          : .ledgerInconsistent(publication: index, completed: completed)
      }
      extraReferences += 1
    }

    if retarget(evidence) {
      completed += 1
      index += 1
      continue
    }
    let clean = abandonUnmigratedKernelTrfsPublications(
      report: report, from: index, firstExtraReferences: extraReferences, ledger: &ledger)
    return clean
      ? .migrationRefused(publication: index, completed: completed)
      : .ledgerInconsistent(publication: index, completed: completed)
  }
  return .complete(publications: completed)
}

/// The opened backing of the kernel swap file. `discardAccepted` records the
/// media's answer to the once-a-boot advisory discard; false does not make
/// the backing unusable because the discard never changes correctness.
public struct KernelTrfsSwapBacking {
  public let store: TrfsSwapStore
  public let discardAccepted: Bool

  public init(store: TrfsSwapStore, discardAccepted: Bool) {
    self.store = store
    self.discardAccepted = discardAccepted
  }
}

/// Open or create the swap file's reserved extent for one boot.
///
/// TRFS v1 never reuses committed sectors and cannot relocate live encrypted
/// slots, so the nonrelocating backing is the governor's whole ceiling rather
/// than only its initially published window. Reserving the ceiling once is
/// what makes every later growth admission a publication of already reserved
/// fixed-stride capacity rather than a move of ciphertext. The memory owner's
/// ledger still starts at the geometry's smaller published prefix; unpublished
/// ceiling slots are not writable until `SwapFileGovernor.prepareWrite` admits
/// them. The once-a-boot discard covers the whole extent before the first
/// frame because no frame of the previous boot is readable under this boot's
/// key.
// Invariant: name and staging are caller-owned for this call and for the
// store's life respectively. The arithmetic below is checked before it is
// converted to sector counts or Int.
public func openKernelTrfsSwapBacking<M: TrfsMedia>(
  volume: inout TrfsVolume<M>,
  directory: UInt64,
  nameBytes name: UnsafeRawBufferPointer,
  governor: borrowing SwapFileGovernor,
  staging: UnsafeMutableRawBufferPointer
) -> KernelTrfsSwapBacking? {
  let geometry = governor.geometry
  guard geometry.stride <= UInt64(Int.max), geometry.ceiling <= UInt64(Int.max) else {
    return nil
  }
  let slotBytes = Int(geometry.stride)
  guard slotBytes > 0, slotBytes <= Int.max - 4095 else { return nil }
  let sectorsPerSlot = UInt64((slotBytes + 4095) / 4096)
  let (sectors, overflow) = geometry.ceiling.multipliedReportingOverflow(by: sectorsPerSlot)
  guard !overflow, sectors != 0,
    let extent = unsafe volume.openExtent(in: directory, nameBytes: name, sectors: sectors),
    let store = unsafe TrfsSwapStore(extent: extent, slotBytes: slotBytes, staging: staging),
    UInt64(store.slots) >= geometry.ceiling
  else { return nil }
  return KernelTrfsSwapBacking(store: store, discardAccepted: store.discardAll(on: volume))
}

/// The TRFS half of `SwapFileGovernor.prepareWrite`'s `extendFile` callback.
/// Because boot reserved the whole ceiling, successful growth is exact
/// arithmetic evidence rather than another media transaction: the target must
/// be inside the geometry's ceiling and the opened extent, and its byte count
/// must be exactly the fixed-stride target the governor computed. False means
/// composition corruption or a smaller pre-existing extent, never a partial
/// growth operation.
public func kernelTrfsSwapBackingCovers(
  store: borrowing TrfsSwapStore,
  geometry: borrowing SwapFileGeometry,
  targetSlots: UInt64,
  targetBytes: UInt64
) -> Bool {
  let (expected, overflow) = targetSlots.multipliedReportingOverflow(by: geometry.stride)
  guard !overflow, expected == targetBytes,
    targetSlots <= geometry.ceiling,
    targetSlots <= UInt64(store.slots)
  else { return false }
  return true
}

/// Load one slot's exact ciphertext prefix from its reserved TRFS sectors.
/// The returned buffer is a prefix of the caller's pinned scratch and remains
/// valid for that scratch's serialized fault operation. This is the TRFS form
/// of the memory owner's `SwapFrameSource`: object memory can authenticate,
/// decrypt, decompress, install and retire through its own invariant while
/// TRFS supplies only the exact bytes the ledger says belong to the slot.
/// Nil means absent ledger metadata, insufficient scratch or a media failure;
/// the caller must treat all three as an unrestorable fault input and must
/// never invent plaintext.
// Invariant: scratch is pinned and exclusive for this fault operation; the
// exact compressed count is checked before its prefix is formed.
public func loadKernelTrfsSwapCiphertext<M: TrfsMedia>(
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  ledger: borrowing SwapLedger,
  slot: Int,
  ciphertextScratch: UnsafeMutableBufferPointer<UInt8>
) -> UnsafeRawBufferPointer? {
  guard let metadata = ledger.metadata(slot), metadata.compressedBytes > 0,
    metadata.compressedBytes <= ciphertextScratch.count,
    let ciphertextBase = ciphertextScratch.baseAddress
  else { return nil }
  let ciphertext = unsafe UnsafeMutableRawBufferPointer(
    start: ciphertextBase, count: metadata.compressedBytes)
  guard unsafe store.load(slot, into: ciphertext, from: volume) else { return nil }
  return UnsafeRawBufferPointer(ciphertext)
}

/// Load one slot's exact ciphertext from TRFS and restore it through the
/// memory owner's authenticated decompressor. `ciphertextScratch` is the
/// fixed pinned frame-read scratch; only the publication's compressed prefix
/// is read. Authentication precedes decryption and decompression, the slot
/// remains active while restoration runs, and a media failure is the same
/// unreadable outcome as tampering because neither may yield plaintext.
// Invariant: all scratch is pinned and exclusive for this fault operation;
// the exact compressed count is checked before either scratch prefix is
// formed.
public func restoreKernelTrfsSwapFrame<M: TrfsMedia, Output: ByteBuffer>(
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  ledger: borrowing SwapLedger,
  key: borrowing BootSwapKey,
  slot: Int,
  ciphertextScratch: UnsafeMutableBufferPointer<UInt8>,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  logicalOutput: inout Output,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapRestoreOutcome {
  guard let metadata = ledger.metadata(slot), metadata.compressedBytes > 0,
    metadata.compressedBytes <= compressedScratch.count,
    logicalOutput.byteCount() == UInt64(metadata.logicalBytes)
  else { return .invalidGeometry }
  guard let ciphertext = unsafe loadKernelTrfsSwapCiphertext(
    volume: volume, store: store, ledger: ledger, slot: slot,
    ciphertextScratch: ciphertextScratch)
  else { return .unreadableOrTampered }
  return unsafe restoreSwappedFrame(
    ledger: ledger, key: key, slot: slot,
    swapInput: ciphertext,
    compressedScratch: compressedScratch, logicalOutput: &logicalOutput,
    nonceScratch: nonceScratch)
}
