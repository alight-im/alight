import KCore
import TarwinMM

// Swap write-out execution in depth (decision RC-021). `SwapTransfer`
// publishes one compressed block transactionally; this executor is the
// bounded walk that turns the ladder's swap assignment into a batch. Its one
// stateful difficulty is different from recompression's: publication does not
// remove the compressed candidate, because the compressed copy must remain
// intact until object owners are retargeted. Every candidate — successful or
// not — is therefore the cursor for the next selection. That is what prevents
// the pass from publishing the same coldest block 32 times, without scanning
// or mutating the compressed pool merely to order the write-out.

/// Logical-frame metadata an object owner supplies for one compressed block.
/// The pool stores compressed bytes and codec, while the object's backing
/// entry owns whether memory tags are part of the frame and how large the
/// authenticated logical frame is. Swap authentication binds both, so the
/// executor never guesses them from pool geometry.
public struct SwapFrameMetadata: Equatable, Sendable {
  public let logicalBytes: Int
  public let tagged: Bool

  public init(logicalBytes: Int, tagged: Bool) {
    self.logicalBytes = logicalBytes
    self.tagged = tagged
  }
}

public typealias SwapFrameMetadataSource = (_ page: CompressedPage) -> SwapFrameMetadata?

/// One block published in a swap batch. The compressed reference remains
/// live; it is the evidence the object-memory composition uses to retarget
/// every owner of that block to `publication.slot` and then release their
/// compressed references. Clone sharing does not duplicate the ciphertext:
/// owners share the slot, with the ledger's references counting them.
public struct SwapBatchPublication: Equatable {
  public let source: CompressedPage
  /// References the compressed pool held in the source when it was
  /// published. This is the exact number of object owners the migration must
  /// account for. The ledger publication begins with one reference; before
  /// exposing a clone-shared slot to that many owners the migration retains
  /// the slot for every owner after the first, using the same count it
  /// validated against the compressed pool.
  public let sourceReferences: UInt32
  public let publication: SwapPublication

  public init(
    source: CompressedPage, sourceReferences: UInt32, publication: SwapPublication
  ) {
    self.source = source
    self.sourceReferences = sourceReferences
    self.publication = publication
  }
}

/// The most swap publications one execution pass reports. This is the same
/// fixed order of work as the compactor budget: enough to write a meaningful
/// batch while a fault burst never waits behind more than 32 bounded frame
/// encryptions, and small enough that reporting is inline storage rather than
/// an allocation under the memory lock.
public func swapBatchExecutionLimit() -> UInt32 { 32 }

/// What one bounded swap write-out batch did. Counts are candidate blocks,
/// not bytes: selection and stopping are in blocks because one frame's cost
/// is bounded by page geometry while compressed size is data-dependent.
public struct SwapBatchReport {
  /// Cold candidates selected from the compressed pool.
  public var attempted: UInt32 = 0
  /// Candidates encrypted and published to swap.
  public var published: UInt32 = 0
  /// Candidates whose compressed reference or owner metadata was not exact.
  /// They remain compressed and are skipped for the rest of the pass.
  public var skippedInvalid: UInt32 = 0
  /// The ledger or backing refused a write. Because slot space and backing
  /// geometry are pass-global, the batch stops rather than spending the rest
  /// of its budget on candidates that cannot be published either.
  public var writeFailed: Bool = false
  /// True when selection reached the end of the cold compressed-block index
  /// before the execution budget was spent.
  public var exhaustedCandidates: Bool = false
  /// Sum of compressed ciphertext bytes published, for exact write-out
  /// accounting without walking the publication array again.
  public var ciphertextBytes: UInt64 = 0

  private var publications = InlineArray<32, SwapBatchPublication?>(repeating: nil)
  public private(set) var publicationCount: Int = 0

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

/// Execute one bounded swap write-out pass over the compressed pool's
/// age-indexed all-block list, coldest first. At most `blocks` candidates are
/// attempted, clamped to `swapBatchExecutionLimit`.
///
/// Publication is intentionally non-destructive. Every returned publication
/// is live in the ledger, and every source block is still live in the
/// compressed segment. The caller retargets object owners and releases the
/// compressed references before ending the serialized memory operation; if
/// owner retargeting cannot complete, `abandonSwapPublication` is the exact
/// abort for publications no owner has consumed. Thus every intermediate
/// state has at least one complete copy of a page.
///
/// Cursor discipline: success does not unlink the candidate, so both success
/// and failure advance `cursor` to the candidate just attempted. A failed
/// write caused by pass-global slot or backing exhaustion stops the batch;
/// candidate-specific invalid metadata merely skips that block. Selection
/// therefore costs the candidates attempted, never pool capacity or history.
// Invariant: scratch and nonceScratch are the caller's pinned storage for
// this pass. They are reused only after each publication has copied or
// encrypted the bytes that used them, and the ledger/authentication state is
// the durable output.
public func executeSwapBatch(
  segment: borrowing CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  metadata: SwapFrameMetadataSource,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> SwapBatchReport {
  var report = SwapBatchReport()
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
    // Owner metadata is candidate-specific. Validate its frame geometry here
    // so a bad owner record is skipped rather than misclassified as the
    // pass-global ledger/backing failure that `.writeFailed` also reports.
    let logical4K = Int(frameBytes(4096, tagged: frameMetadata.tagged))
    let logical16K = Int(frameBytes(16384, tagged: frameMetadata.tagged))
    let validLogical = frameMetadata.logicalBytes == logical4K
      || frameMetadata.logicalBytes == logical16K
    guard validLogical else {
      report.skippedInvalid += 1
      continue
    }
    let outcome = unsafe publishCompressedPageToSwap(
      segment: segment, page: candidate,
      logicalBytes: frameMetadata.logicalBytes, tagged: frameMetadata.tagged,
      ledger: &ledger, key: key, scratch: scratch, swapOutput: swapOutput,
      nonceScratch: nonceScratch)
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

/// True when another bounded swap batch may have candidates: this one spent
/// its effective execution budget without reaching the cold-index end and did
/// not stop because write-out itself was unavailable. A batch stopped by a
/// full ledger must not be repeated until the swap file grows or slots are
/// retired; repeating it would only reselect the same coldest block.
public func swapBatchWorkRemains(_ report: SwapBatchReport, budget: UInt32) -> Bool {
  if budget == 0 || report.writeFailed { return false }
  let effective = budget < swapBatchExecutionLimit() ? budget : swapBatchExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}
