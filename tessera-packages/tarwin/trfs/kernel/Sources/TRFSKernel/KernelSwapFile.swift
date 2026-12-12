import KCore
import TRFS
import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim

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
/// report for bytes that never reached the extent. Publication itself is
/// tarwin-mm's generalized `publishCompressedPageToSwap`, so the compressed
/// byte count and authenticated ledger metadata reported to owner adoption
/// are validated by the memory owner rather than re-stated here.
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

    let outcome = unsafe withKernelTrfsSwapSlotPublisher(volume: volume, store: store) { publisher in
      unsafe publishCompressedPageToSwap(
        segment: segment, page: candidate,
        logicalBytes: frameMetadata.logicalBytes, tagged: frameMetadata.tagged,
        ledger: &ledger, key: key, nonceScratch: nonceScratch,
        publisher: publisher, scratch: scratch)
    }
    switch outcome {
    case .published(let publication):
      report.published += 1
      report.notePublication(
        source: candidate, sourceReferences: sourceReferences, publication: publication)
    case .invalidCompressedReference, .scratchTooSmall:
      report.skippedInvalid += 1
    case .writeFailed:
      report.writeFailed = true
    }
    if report.writeFailed { break }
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

/// The memory-owner adoption port for one staged TRFS publication. The
/// ledger is passed through rather than captured because this file already
/// holds it for the batch transaction; production wiring calls
/// `adoptSwapPublicationOwners` with this ledger and the serialized compressed
/// segment, so tarwin-mm itself validates the exact owner chain and converts
/// the publication's initial reference into the exact clone-shared owner
/// cardinality.
public typealias KernelTrfsSwapPublicationAdoption = (
  _ evidence: SwapBatchPublication,
  _ ledger: inout SwapLedger
) -> CompressedSwapAdoption

/// Run `body` with the adoption port wired exactly to tarwin-mm's owner
/// migration primitive. The closure is deliberately scoped because it borrows
/// the object space and mutates the compressed pool only inside the caller's
/// serialized batch-migration transaction; it is not a second ownership copy
/// that can outlive those objects. This is the production `adopt` argument of
/// `completeKernelTrfsSwapBatchMigration` for a split TRFS write-out
/// composition.
// Invariant: space and pool are the caller's serialized memory-owner objects
// for the whole body; the closure forwards each publication unchanged and
// keeps no backing reference of its own.
public func withKernelTrfsSwapPublicationAdoption<Result>(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  _ body: (KernelTrfsSwapPublicationAdoption) -> Result
) -> Result {
  body { evidence, ledger in
    adoptSwapPublicationOwners(
      space: space, source: evidence.source, publication: evidence.publication,
      pool: &pool, ledger: &ledger)
  }
}

/// Result of the owner-adoption half of a TRFS swap batch. Completed
/// publications remain live for their new object owners; a failed adoption is
/// answered with tarwin-mm's exact adoption and abort evidence, while every
/// later publication no owner ever named is abandoned independently.
public enum KernelTrfsSwapMigrationOutcome: Equatable, Sendable {
  /// Every publication was adopted. The value is their count.
  case complete(publications: Int)
  /// Adoption refused or could not consume one publication after completing
  /// earlier independent publications. `abort` is the exact transaction-abort
  /// evidence for that publication; `tailAbandoned` is true only when every
  /// later unconsumed publication was retired by exact nonce and metadata.
  case adoptionFailed(
    publication: Int, completed: Int, adoption: CompressedSwapAdoption,
    abort: SwapPublicationAbortReport, tailAbandoned: Bool)
}

/// Abandon every publication from `index` onward. Publications before it are
/// already object-owned and are deliberately untouched: each compressed page
/// is an independent migration unit, so a later refusal neither rolls back
/// nor strands an earlier completed page. Every abandoned publication still
/// carries only its initial transaction reference, because object-owner
/// adoption is the operation that would have changed that cardinality.
private func abandonUnmigratedKernelTrfsPublications(
  report: borrowing KernelTrfsSwapBatchReport,
  from index: Int,
  ledger: inout SwapLedger
) -> Bool {
  var clean = true
  var current = index
  while current < report.publicationCount {
    guard let evidence = report.publication(current) else { return false }
    if !abandonSwapPublication(ledger: &ledger, publication: evidence.publication) {
      clean = false
    }
    current += 1
  }
  return clean
}

/// Complete the owner-adoption transaction of a non-destructive TRFS write-
/// out batch. Publications are handled in commit order. `adopt` must be the
/// memory owner's exact adoption edge — production wiring passes its ledger
/// argument to `adoptSwapPublicationOwners` — because only tarwin-mm can
/// validate the compressed-owner chain and move every reference atomically.
/// TRFS deliberately performs no reference retention here: adoption converts
/// the initial publication reference into the first owner and retains the
/// exact clone-sharing cardinality itself. Doing it twice would over-count
/// every shared slot and could make a later abort destroy live backing.
///
/// A refusal is not a batch-wide rollback: earlier pages already have owners
/// and remain correct, the refused page remains compressed, tarwin-mm's abort
/// discipline is applied to its publication, and every later unconsumed
/// publication is retired with exact nonce/metadata evidence so its slot can
/// be reused. An already consumed or mismatched publication is not forced
/// back by slot number; the returned adoption and abort values distinguish
/// that composition corruption from an ordinary owner-validation refusal.
public func completeKernelTrfsSwapBatchMigration(
  report: borrowing KernelTrfsSwapBatchReport,
  ledger: inout SwapLedger,
  adopt: KernelTrfsSwapPublicationAdoption
) -> KernelTrfsSwapMigrationOutcome {
  var completed = 0
  var index = 0
  while index < report.publicationCount {
    guard let evidence = report.publication(index) else {
      let abort = SwapPublicationAbortReport()
      return .adoptionFailed(
        publication: index, completed: completed, adoption: .invalidPublication,
        abort: abort, tailAbandoned: false)
    }
    let adoption = adopt(evidence, &ledger)
    if case .adopted = adoption {
      completed += 1
      index += 1
      continue
    }
    let abort = abortUnconsumedSwapPublication(
      ledger: &ledger, publication: evidence.publication, adoption: adoption)
    let tailAbandoned = abandonUnmigratedKernelTrfsPublications(
      report: report, from: index + 1, ledger: &ledger)
    return .adoptionFailed(
      publication: index, completed: completed, adoption: adoption,
      abort: abort, tailAbandoned: tailAbandoned)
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

/// Bytes of pinned staging memory the backing of `geometry` requires.
/// A slot's ciphertext length is the governor's fixed logical stride, while
/// TRFS media transfers whole sectors; the pin is that stride rounded up to
/// one exact sector multiple. Nil means the geometry cannot be represented in
/// this kernel's address-sized memory, never permission to use a smaller
/// buffer.
public func kernelTrfsSwapStagingBytes(geometry: borrowing SwapFileGeometry) -> Int? {
  guard geometry.stride <= UInt64(Int.max) else { return nil }
  let stride = Int(geometry.stride)
  guard stride > 0, stride <= Int.max - 4095 else { return nil }
  let sectors = (stride + 4095) / 4096
  let (bytes, overflow) = sectors.multipliedReportingOverflow(by: 4096)
  guard !overflow else { return nil }
  return bytes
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
/// key. `staging` must be exactly `kernelTrfsSwapStagingBytes` for the
/// geometry; that wiring is validated before the namespace or extent
/// allocation is touched, so a wiring error leaves no half-created swap file.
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
  guard slotBytes > 0, slotBytes <= Int.max - 4095,
    let stagingBytes = kernelTrfsSwapStagingBytes(geometry: geometry),
    staging.count == stagingBytes
  else { return nil }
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

/// The retainable form of TRFS's swap-file growth callback for memory
/// reclaim ownership. The opened extent already covers the ceiling, so the
/// closure copies only the fixed slot capacity, stride and ceiling needed for
/// exact arithmetic validation. It never issues a media transaction and does
/// not capture the store's staging pin or noncopyable volume state.
public func kernelTrfsSwapFileExtension(
  store: TrfsSwapStore,
  geometry: SwapFileGeometry
) -> (UInt64, UInt64) -> Bool {
  let slots = UInt64(store.slots)
  let stride = geometry.stride
  let ceiling = geometry.ceiling
  return { targetSlots, targetBytes in
    let (expected, overflow) = targetSlots.multipliedReportingOverflow(by: stride)
    return !overflow && expected == targetBytes && targetSlots <= ceiling && targetSlots <= slots
  }
}

/// Pinned wiring of TRFS's durable slot-publication edge. The memory
/// composition's reclaim-ownership table may retain a `SwapSlotPublisher`
/// beyond one call, while `TrfsVolume` is noncopyable; this state copies only
/// the raw volume wiring and fixed store value. The
/// composition that installs it must keep the pointed-to volume, its media
/// and the store's staging pin alive, pinned and serialized for exactly the
/// publisher's lifetime.
@safe
public struct KernelTrfsSwapSlotPublisherState<M: TrfsMedia> {
  private let volume: UnsafePointer<TrfsVolume<M>>
  private let store: TrfsSwapStore

  // Invariant: volume names a pinned initialized object for every use of the
  // state and any publisher made from it. The state copies no ownership and
  // must never be formed from a moving local merely because its address is
  // temporarily representable.
  @unsafe public init(
    volume: UnsafePointer<TrfsVolume<M>>,
    store: TrfsSwapStore
  ) {
    unsafe self.volume = volume
    self.store = store
  }

  /// Publish one already copied compressed frame through TRFS's encrypted
  /// write-out edge. A non-nil answer means its ciphertext was committed to
  /// the slot's reserved sectors before the pinned staging buffer can be
  /// reused, exactly as `SwapSlotPublisher` requires.
  // Invariant: as the initializer. This method is called only inside the
  // memory owner's serialized write-out operation; scratch arguments are the
  // operation's pinned storage.
  @unsafe public func publish(
    compressed: UnsafeRawBufferPointer,
    logicalBytes: Int,
    tagged: Bool,
    codec: CompressedCodec,
    ledger: inout SwapLedger,
    key: borrowing BootSwapKey,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>
  ) -> Int? {
    unsafe trfsSwapOut(
      volume: volume.pointee, store: store, ledger: &ledger, key: key,
      compressed: compressed, logicalBytes: logicalBytes, tagged: tagged,
      codec: codec, nonceScratch: nonceScratch)
  }
}

/// Make the escaping `SwapSlotPublisher` a memory reclaim-ownership table can
/// retain. Escaping is safe only under the state's explicit pinning and
/// serialization invariant: the closure captures
/// the small state value, not the noncopyable volume behind its pointer.
// Invariant: as `KernelTrfsSwapSlotPublisherState.init`.
@unsafe public func kernelTrfsSwapSlotPublisher<M: TrfsMedia>(
  state: KernelTrfsSwapSlotPublisherState<M>
) -> SwapSlotPublisher {
  { compressed, logicalBytes, tagged, codec, ledger, key, nonceScratch in
    unsafe state.publish(
      compressed: compressed, logicalBytes: logicalBytes, tagged: tagged,
      codec: codec, ledger: &ledger, key: key, nonceScratch: nonceScratch)
  }
}

/// Run `body` with TRFS's durable publication edge in the memory owner's
/// `SwapSlotPublisher` form. The closure is valid only inside `body`; it adds
/// no batching, caching or durability decision of its own. Every non-nil slot
/// answer has already committed the encrypted frame to reserved sectors, so
/// object-owner adoption may expose it as backing.
// Invariant: the store's staging pin and the volume's media wiring are
// pinned and exclusive for the enclosing serialized write-out operation.
public func withKernelTrfsSwapSlotPublisher<M: TrfsMedia, Result>(
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  _ body: (SwapSlotPublisher) -> Result
) -> Result {
  unsafe body { compressed, logicalBytes, tagged, codec, ledger, key, nonceScratch in
    unsafe trfsSwapOut(
      volume: volume, store: store, ledger: &ledger, key: key,
      compressed: compressed, logicalBytes: logicalBytes, tagged: tagged,
      codec: codec, nonceScratch: nonceScratch)
  }
}

/// What one owner-aware compressed-to-swap batch over TRFS did. `batch` is
/// the victim-pass accounting shape exactly; the optional failure evidence
/// preserves the publication, adoption and abort facts that shape cannot
/// carry. Every optional failure value is nil and `ownerEvidenceMissing` is
/// false after a batch whose every attempted conversion completed.
public struct KernelTrfsObjectSwapBatchReport: Equatable, Sendable {
  public var batch = ObjectSwapBatchReport()
  public private(set) var publicationFailure: SwapPublicationOutcome?
  public private(set) var adoptionFailure: CompressedSwapAdoption?
  public private(set) var adoptionAbort: SwapPublicationAbortReport?
  /// Object memory's candidate interface selected an owner whose exact
  /// backing identity was no longer the compressed block it named. This is
  /// composition-invariant evidence distinct from backing or adoption refusal.
  public private(set) var ownerEvidenceMissing = false

  public init() {}

  mutating func notePublicationFailure(_ outcome: SwapPublicationOutcome) {
    publicationFailure = outcome
  }

  mutating func noteOwnerEvidenceMissing() {
    ownerEvidenceMissing = true
  }

  mutating func noteAdoptionFailure(
    _ adoption: CompressedSwapAdoption, abort: SwapPublicationAbortReport
  ) {
    adoptionFailure = adoption
    adoptionAbort = abort
  }
}

/// Execute a bounded owner-aware compressed-to-swap batch through TRFS's
/// durable publication edge. This is the TRFS form of tarwin-mm's owner-aware
/// batch: object memory chooses the coldest owner candidate, the exact owner
/// record supplies the compressed block and tagged-frame metadata, TRFS
/// commits the encrypted frame to reserved sectors before the slot answer,
/// and tarwin-mm then retargets every clone-shared owner in the same
/// serialized operation. Unlike the memory-image executor there is no
/// `SwapFrameSink`: the fixed stride is sector backing behind one staging
/// pin, so returning a writable window without committing it would let the
/// next frame overwrite ciphertext that object memory already named.
///
/// Successful conversions remove their compressed owner references, so the
/// next selection naturally advances. A publication or adoption refusal ends
/// the batch because the public candidate interface has no failure cursor;
/// immediate rotation or repetition would reselect the same still-compressed
/// block. A failed adoption receives tarwin-mm's exact abort discipline, and
/// the publication/adoption/abort evidence remains in the result even though
/// the victim-pass report shape carries only the bounded counts.
// Invariant: compressedScratch, nonceScratch, the store's staging pin and
// the volume's media wiring are pinned and exclusive for this serialized
// batch. Reuse of the staging pin is safe because publication commits one
// frame before this loop selects the next.
public func executeKernelTrfsObjectSwapBatch<M: TrfsMedia>(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  coldThreshold: UInt8,
  blocks: UInt32,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> KernelTrfsObjectSwapBatchReport {
  var outcomeReport = KernelTrfsObjectSwapBatchReport()
  let limit = blocks < swapBatchExecutionLimit() ? blocks : swapBatchExecutionLimit()
  unsafe withKernelTrfsSwapSlotPublisher(volume: volume, store: store) { publisher in
    conversionLoop: while outcomeReport.batch.attempted < limit {
      guard let candidate = space.swapCandidate(pool: pool, coldThreshold: coldThreshold) else {
        outcomeReport.batch.exhaustedCandidates = true
        break
      }
      outcomeReport.batch.attempted += 1
      guard let identity = space.backingIdentity(of: candidate.handle, page: candidate.page),
        identity.storage == .compressedBlock,
        let compressed = identity.compressed
      else {
        outcomeReport.noteOwnerEvidenceMissing()
        outcomeReport.batch.failed += 1
        break
      }
      let logicalBytes = Int(frameBytes(UInt64(space.pageSize), tagged: identity.tagged))
      let outcome = unsafe publishCompressedPageToSwap(
        segment: pool, page: compressed,
        logicalBytes: logicalBytes, tagged: identity.tagged,
        ledger: &ledger, key: key, nonceScratch: nonceScratch,
        publisher: publisher, scratch: compressedScratch)
      switch outcome {
      case .published(let publication):
        let adoption = adoptSwapPublicationOwners(
          space: space, source: compressed, publication: publication,
          pool: &pool, ledger: &ledger)
        if case .adopted = adoption {
          outcomeReport.batch.swapped += 1
        } else {
          let abort = abortUnconsumedSwapPublication(
            ledger: &ledger, publication: publication, adoption: adoption)
          outcomeReport.noteAdoptionFailure(adoption, abort: abort)
          outcomeReport.batch.failed += 1
          break conversionLoop
        }
      case .invalidCompressedReference, .scratchTooSmall, .writeFailed:
        outcomeReport.notePublicationFailure(outcome)
        outcomeReport.batch.failed += 1
        break conversionLoop
      }
    }
  }
  return outcomeReport
}

/// Exact post-batch evidence for one directory victim, accessed through the
/// composition's serialized segment port. Nil means either the directory
/// named no live segment or the access port refused to run; both are the
/// victim pass's composition-invariant missing-victim case.
private func kernelTrfsSwapVictimEvidence<M: TrfsMedia>(
  victim: Int,
  coldThreshold: UInt8,
  budget: UInt32,
  space: borrowing MemoryObjectSpace,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapVictimBatchEvidence? {
  var evidence: SwapVictimBatchEvidence?
  let present = withPoolSegment(victim) { segment in
    let outcome = unsafe executeKernelTrfsObjectSwapBatch(
      space: space, pool: &segment, volume: volume, store: store,
      coldThreshold: coldThreshold, blocks: budget,
      ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
    evidence = SwapVictimBatchEvidence(
      report: outcome.batch, liveBytes: UInt32(segment.usedBytes),
      pageCount: compressedSegmentPageCount(segment),
      coldestAge: compressedSegmentColdestAge(segment))
  }
  guard present else { return nil }
  return evidence
}

/// Execute one bounded victim-ordered swap pass whose owner-aware conversions
/// publish through TRFS. Victim choice, budget division, repeated-victim
/// detection and accounting republication remain tarwin-mm's
/// `executeSwapVictimPass`; this adapter supplies only the serialized access
/// to each real compressed segment and the TRFS durable publication edge.
// Invariant: as `executeKernelTrfsObjectSwapBatch`; all memory-owner tables,
// pool segments, volume media and pinned scratch are serialized for the pass.
public func executeKernelTrfsSwapVictimPass<M: TrfsMedia>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapVictimPassReport {
  executeSwapVictimPass(
    directory: &directory, thresholds: thresholds, blocks: blocks
  ) { victim, cold, budget in
    unsafe kernelTrfsSwapVictimEvidence(
      victim: victim, coldThreshold: cold, budget: budget,
      space: space, volume: volume, store: store,
      withPoolSegment: withPoolSegment, ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
  }
}

/// Execute the swap rung's repeated bounded victim passes over TRFS backing.
/// The rung's quantum repetition, assignment deficit and stop conditions are
/// tarwin-mm's; TRFS supplies only complete owner-aware conversion through
/// its one-slot-at-a-time durable publication edge.
// Invariant: as `executeKernelTrfsSwapVictimPass`.
public func executeKernelTrfsSwapVictimRung<M: TrfsMedia>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapVictimRungReport {
  executeSwapVictimRung(
    directory: &directory, thresholds: thresholds, pages: pages
  ) { victim, cold, budget in
    unsafe kernelTrfsSwapVictimEvidence(
      victim: victim, coldThreshold: cold, budget: budget,
      space: space, volume: volume, store: store,
      withPoolSegment: withPoolSegment, ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
  }
}

/// Execute a governed victim-ordered swap rung over TRFS. Planning happens
/// first and closes its ledger access before victim conversion, exactly as
/// tarwin-mm's ownership contract requires: TRFS's already reserved ceiling
/// is validated as backing growth, free published slots cap the assignment,
/// then every conversion publishes and is adopted inside the victim batch.
/// TRFS cannot use the generic governed runner directly because its correct
/// batch step needs the same swap ledger the preparation mutates; this
/// composition preserves that ordering without overlapping access.
// Invariant: as `executeKernelTrfsSwapVictimPass`; governor, ledger,
// directory and segment storage are the caller's serialized memory-owner
// state for the whole operation.
public func executeGovernedKernelTrfsSwapVictimRung<M: TrfsMedia>(
  governor: inout SwapFileGovernor,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> GovernedSwapVictimRungReport {
  let plan = planGovernedSwapVictimWrite(
    governor: &governor, ledger: &ledger, pages: pages,
    extendFile: kernelTrfsSwapFileExtension(store: store, geometry: governor.geometry))
  var empty = SwapVictimRungReport()
  empty.assigned = pages
  guard !plan.geometryBlocked, plan.fileLimitedPages != 0 else {
    return GovernedSwapVictimRungReport(
      preparation: plan.preparation, freeSlots: plan.freeSlots,
      geometryBlocked: plan.geometryBlocked, rung: empty)
  }
  var rung = unsafe executeKernelTrfsSwapVictimRung(
    space: space, directory: &directory, thresholds: thresholds,
    pages: plan.fileLimitedPages, volume: volume, store: store,
    withPoolSegment: withPoolSegment, ledger: &ledger, key: key,
    compressedScratch: compressedScratch, nonceScratch: nonceScratch)
  rung.assigned = pages
  return GovernedSwapVictimRungReport(
    preparation: plan.preparation, freeSlots: plan.freeSlots,
    geometryBlocked: false, rung: rung)
}

/// Execute a bounded owner-aware compressed-to-swap batch through TRFS with
/// the virtual-memory backing-transfer machine joined. This is the production
/// form of `executeKernelTrfsObjectSwapBatch` whenever compressed backing can
/// have translation consumers: the director must prove the compressed block's
/// `.swapOut` transfer ready before the publisher runs, large sharing fan-out
/// blocks the quantum after one bounded revocation batch rather than being
/// swept inside the memory-owner lock, an incomplete transfer is cancelled
/// before the quantum returns, and the exact pre-mutation backing snapshot is
/// completed or cancelled after adoption. TRFS still supplies only the durable
/// slot edge; victim selection, owner validation, clone-shared adoption and
/// transfer ownership remain in tarwin-mm.
// Invariant: as `executeKernelTrfsObjectSwapBatch`; director, cursor and the
// invalidation port are the caller's serialized virtual-memory coordination
// state for the same operation.
public func executeVirtKernelTrfsObjectSwapBatch<M: TrfsMedia>(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  coldThreshold: UInt8,
  blocks: UInt32,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtSwapBatchReport {
  unsafe withKernelTrfsSwapSlotPublisher(volume: volume, store: store) { publisher in
    unsafe executeVirtSwapBatchWithPublisher(
      space: space, pool: &pool, coldThreshold: coldThreshold, blocks: blocks,
      ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      publisher: publisher,
      director: director, revocationCursor: &revocationCursor,
      invalidate: invalidate)
  }
}

/// Exact post-batch evidence for one virt-joined directory victim. Nil is
/// the victim pass's missing-victim case exactly as in the unjoined adapter;
/// transfer blockage is evidence inside the batch, never a missing segment.
private func kernelTrfsVirtSwapVictimEvidence<M: TrfsMedia>(
  victim: Int,
  coldThreshold: UInt8,
  budget: UInt32,
  space: borrowing MemoryObjectSpace,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> SwapVictimBatchEvidence? {
  var evidence: SwapVictimBatchEvidence?
  // The invalidation port is non-escaping in fact: victim-segment access and
  // every conversion run inside this one serialized call. The wrapper is the
  // type system's re-entrancy boundary for passing that port through the
  // segment-access closure; nothing stores either closure.
  let present = withoutActuallyEscaping(invalidate) { invalidate in
    withPoolSegment(victim) { segment in
      let outcome = unsafe executeVirtKernelTrfsObjectSwapBatch(
        space: space, pool: &segment, volume: volume, store: store,
        coldThreshold: coldThreshold, blocks: budget,
        ledger: &ledger, key: key,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        director: director, revocationCursor: &revocationCursor,
        invalidate: invalidate)
      evidence = SwapVictimBatchEvidence(
        report: outcome.base, liveBytes: UInt32(segment.usedBytes),
        pageCount: compressedSegmentPageCount(segment),
        coldestAge: compressedSegmentColdestAge(segment),
        blocked: outcome.blocked,
        transferFinishRefusals: outcome.transferFinishRefusals,
        incompleteTransferCancellations: outcome.incompleteTransferCancellations,
        cancellationRefusals: outcome.cancellationRefusals)
    }
  }
  guard present else { return nil }
  return evidence
}

/// Execute one bounded victim-ordered swap pass whose conversions publish
/// through TRFS after virtual-memory revocation. Victim choice, budget
/// division, repeated-victim detection and accounting republication remain
/// tarwin-mm's `executeSwapVictimPass`; the backing-transfer machine decides
/// whether a selected compressed block may mutate in this quantum, and TRFS
/// commits each accepted frame to reserved sectors before adoption.
// Invariant: as `executeVirtKernelTrfsObjectSwapBatch`; all memory-owner,
// virt-director, pool-segment, volume-media and pinned-scratch state is
// serialized for the pass.
public func executeVirtKernelTrfsSwapVictimPass<M: TrfsMedia>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> SwapVictimPassReport {
  executeSwapVictimPass(
    directory: &directory, thresholds: thresholds, blocks: blocks
  ) { victim, cold, budget in
    unsafe kernelTrfsVirtSwapVictimEvidence(
      victim: victim, coldThreshold: cold, budget: budget,
      space: space, volume: volume, store: store,
      withPoolSegment: withPoolSegment, ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      director: director, revocationCursor: &revocationCursor,
      invalidate: invalidate)
  }
}

/// Execute the virt-joined swap rung over TRFS backing. This adapter is the
/// generic victim rung with TRFS's one-frame-at-a-time durable publisher
/// installed: every conversion first proves its compressed backing's
/// translations revoked in the director's bounded quanta, every incomplete
/// fan-out transfer is cancelled before the quantum ends, and clone-shared
/// owner adoption still completes inside the conversion whose ciphertext is
/// already on the reserved extent.
// Invariant: as `executeVirtKernelTrfsSwapVictimPass`.
public func executeVirtKernelTrfsSwapVictimRung<M: TrfsMedia>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> SwapVictimRungReport {
  unsafe withKernelTrfsSwapSlotPublisher(volume: volume, store: store) { publisher in
    unsafe executeVirtSwapVictimRungWithPublisher(
      space: space, directory: &directory, thresholds: thresholds, pages: pages,
      ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      publisher: publisher, withPoolSegment: withPoolSegment,
      director: director, revocationCursor: &revocationCursor,
      invalidate: invalidate)
  }
}

/// Execute governed victim-ordered virt write-out over TRFS. The governor's
/// preparation runs before victim conversion and TRFS's already reserved
/// ceiling is its exact growth backing; inside the file-limited assignment
/// every conversion follows the virtual-memory transfer rules above. Growth
/// policy, victim ordering, revocation and owner migration therefore meet in
/// one serialized operation without making TRFS aware of translation consumers
/// or making the memory owner aware of sector staging.
// Invariant: as `executeVirtKernelTrfsSwapVictimPass`; governor, ledger,
// directory, segment storage and director state are the caller's serialized
// memory-owner state for the whole operation.
public func executeGovernedVirtKernelTrfsSwapVictimRung<M: TrfsMedia>(
  governor: inout SwapFileGovernor,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  withPoolSegment: PoolSegmentAccess,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> GovernedSwapVictimRungReport {
  let extendFile = kernelTrfsSwapFileExtension(store: store, geometry: governor.geometry)
  return unsafe withKernelTrfsSwapSlotPublisher(volume: volume, store: store) { publisher in
    unsafe executeGovernedVirtSwapVictimRungWithPublisher(
      governor: &governor, space: space, directory: &directory,
      thresholds: thresholds, pages: pages,
      ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      publisher: publisher, withPoolSegment: withPoolSegment,
      director: director, revocationCursor: &revocationCursor,
      invalidate: invalidate, extendFile: extendFile)
  }
}

/// Load one slot's exact ciphertext prefix from its reserved TRFS sectors.
/// The returned buffer is a read-only prefix of the store's pinned,
/// sector-aligned staging memory. `TrfsSwapStore.load` already stages every
/// sector there; copying the ciphertext again into a second pin would cost a
/// frame-sized memory pass without changing ownership, because the memory
/// composition serializes restoration with write-out and with any later load.
/// Authentication must consume the bytes before the next serialized backing
/// access reuses that pin. Nil means absent ledger metadata, impossible slot
/// geometry or a media failure; the caller must treat all three as an
/// unrestorable fault input and must never invent plaintext.
// Invariant: the store's staging pin is pinned and exclusive for this
// serialized fault operation; the exact compressed count is checked before
// its prefix is formed.
public func loadKernelTrfsSwapCiphertext<M: TrfsMedia>(
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  ledger: borrowing SwapLedger,
  slot: Int
) -> UnsafeRawBufferPointer? {
  guard let metadata = ledger.metadata(slot), metadata.compressedBytes > 0,
    let staged = unsafe store.stage(slot), metadata.compressedBytes <= staged.count,
    let stagedBase = staged.baseAddress
  else { return nil }
  let ciphertext = unsafe UnsafeMutableRawBufferPointer(
    start: stagedBase, count: metadata.compressedBytes)
  guard unsafe store.load(slot, into: ciphertext, from: volume) else { return nil }
  return UnsafeRawBufferPointer(ciphertext)
}

/// Pinned wiring of TRFS's slot-indexed ciphertext source. Unlike the
/// non-escaping adapter below, this value may be captured by the memory
/// composition's long-lived `SwapFrameSource`: it copies only raw pointers
/// and the fixed store value, never the noncopyable volume or ledger. The
/// composition that installs it must keep both pointed-to objects, the media
/// they own and the store's staging pin pinned and serialized for exactly the
/// source's lifetime.
@safe
public struct KernelTrfsSwapFrameSourceState<M: TrfsMedia> {
  private let volume: UnsafePointer<TrfsVolume<M>>
  private let store: TrfsSwapStore
  private let ledger: UnsafePointer<SwapLedger>

  // Invariant: volume and ledger name pinned initialized objects and the
  // store's staging pin is pinned exclusive memory, all for every use of the
  // state and any source made from it. The state copies no ownership and must
  // never be formed from a moving local merely because its address is
  // temporarily representable.
  @unsafe public init(
    volume: UnsafePointer<TrfsVolume<M>>,
    store: TrfsSwapStore,
    ledger: UnsafePointer<SwapLedger>
  ) {
    unsafe self.volume = volume
    self.store = store
    unsafe self.ledger = ledger
  }

  /// Load one publication's exact compressed ciphertext prefix into the
  /// pinned staging memory. See `loadKernelTrfsSwapCiphertext`; nil never
  /// exposes a partial or invented frame.
  // Invariant: as the initializer. This method is called only inside the
  // memory owner's serialized backing-restoration operation.
  @unsafe public func load(_ slot: Int) -> UnsafeRawBufferPointer? {
    unsafe loadKernelTrfsSwapCiphertext(
      volume: volume.pointee, store: store, ledger: ledger.pointee, slot: slot)
  }
}

/// Make the escaping `SwapFrameSource` a memory backing-provider table can
/// retain. Escaping is safe only under the state's explicit pinning and
/// serialization invariant: the closure captures the small state value, not
/// the volume or ledger objects behind its pointers.
// Invariant: as `KernelTrfsSwapFrameSourceState.init`.
@unsafe public func kernelTrfsSwapFrameSource<M: TrfsMedia>(
  state: KernelTrfsSwapFrameSourceState<M>
) -> SwapFrameSource {
  { slot in unsafe state.load(slot) }
}

/// Run `body` with the memory owner's slot-indexed swap source form of the
/// TRFS loader. The source is valid only inside `body`: its returned bytes
/// are the store's pinned staging, so a restoration operation must consume or
/// copy them before the next source call or write-out reuses that pin. The
/// memory owner serializes compressed/swap backing restoration with the
/// ledger and object tables; this adapter deliberately adds no second
/// ordering, copy or caching decision of its own.
///
/// Each source call reads exactly the ledger publication's compressed prefix
/// from the reserved extent. Nil means absent metadata, impossible slot
/// geometry or media failure, all of which the memory owner already treats as
/// an unrestorable backing input rather than plaintext.
// Invariant: the store's staging pin is pinned and exclusive for the
// enclosing serialized fault or backing-restoration operation. The
// non-escaping source never outlives `body`.
public func withKernelTrfsSwapFrameSource<M: TrfsMedia, Result>(
  volume: borrowing TrfsVolume<M>,
  store: TrfsSwapStore,
  ledger: borrowing SwapLedger,
  _ body: (SwapFrameSource) -> Result
) -> Result {
  unsafe body { slot in
    unsafe loadKernelTrfsSwapCiphertext(
      volume: volume, store: store, ledger: ledger, slot: slot)
  }
}

/// Load one slot's exact ciphertext from TRFS and restore it through the
/// memory owner's authenticated decompressor. Only the publication's
/// compressed prefix is read, into the store's pinned staging without a
/// second ciphertext copy. Authentication precedes decryption and
/// decompression, the slot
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
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  logicalOutput: inout Output,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapRestoreOutcome {
  guard let metadata = ledger.metadata(slot), metadata.compressedBytes > 0,
    metadata.compressedBytes <= compressedScratch.count,
    logicalOutput.byteCount() == UInt64(metadata.logicalBytes)
  else { return .invalidGeometry }
  guard let ciphertext = unsafe loadKernelTrfsSwapCiphertext(
    volume: volume, store: store, ledger: ledger, slot: slot)
  else { return .unreadableOrTampered }
  return unsafe restoreSwappedFrame(
    ledger: ledger, key: key, slot: slot,
    swapInput: ciphertext,
    compressedScratch: compressedScratch, logicalOutput: &logicalOutput,
    nonceScratch: nonceScratch)
}
