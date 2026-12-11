import TarwinMM

// Swap publication adoption in depth. `SwapTransfer` writes ciphertext
// without destroying the compressed source; tarwin-mm owns the reverse-owner
// index that can move every object reference atomically. This file is the
// small exact join between those mechanisms. It exists because backing
// implementations with staged or sector media cannot use the legacy whole-
// operation memory-image helper: they publish one frame through their own
// durability edge, then must still consume that publication through the same
// owner cardinality, ledger-reference and clone-sharing rules.

/// Attach object ownership to one non-destructively published swap frame.
/// The result is tarwin-mm's exact adoption outcome. Adoption itself never
/// partially moves owners. `.invalidCompressedBacking` and
/// `.referenceCapacity` leave a valid unconsumed publication abortable with
/// `abandonSwapPublication`; invalid publication evidence and an already
/// consumed publication are not safe abort operations.
///
/// `source` must be the compressed block whose bytes were published. The
/// memory owner validates the block's stored length, codec, logical frame
/// geometry, exact owner chain and compressed reference cardinality against
/// the authenticated ledger metadata before retargeting anything. Ledger
/// references then count object owners exactly: the initial publication
/// reference becomes the first owner and each clone-shared owner after it is
/// one explicit retain.
// Invariant: pool and ledger are the memory owner's serialized storage for
// this call, exactly as in tarwin-mm's adoption primitive.
public func adoptSwapPublicationOwners(
  space: borrowing MemoryObjectSpace,
  source: CompressedPage,
  publication: SwapPublication,
  pool: inout CompressedSegment,
  ledger: inout SwapLedger
) -> CompressedSwapAdoption {
  space.adoptCompressedSwapPublication(
    source,
    slot: publication.slot,
    nonce: publication.nonce,
    compressedBytes: publication.compressedBytes,
    logicalBytes: publication.logicalBytes,
    tagged: publication.tagged,
    codec: publication.codec,
    pool: &pool,
    ledger: &ledger)
}

/// What the failure edge of one adoption did with its still-unconsumed
/// publication. Successful adoption needs no abort report because the slot
/// is then live object backing.
public struct SwapPublicationAbortReport: Equatable, Sendable {
  /// Adoption failed in a way that leaves the publication transactionally
  /// intact, and the exact abort retired it.
  public var abandoned = false
  /// Adoption failed in an abortable way but the ledger refused the exact
  /// metadata/nonce abort. This is coordination-invariant evidence, never a
  /// successful object mutation.
  public var abandonRefused = false
  /// The adoption evidence did not name the ledger's active publication, so
  /// no exact abort could even be attempted.
  public var invalidPublicationEvidence = false
  /// The exact publication already carried more than its initial transaction
  /// reference. It was deliberately not aborted because live backing may own
  /// those references.
  public var leftConsumed = false

  public init() {}
}

/// Apply the correct transaction-abort discipline to a failed adoption. A
/// caller that creates a publication and cannot attach it to object owners
/// uses this edge before ending the serialized operation: the compressed
/// source remains intact, so abandoning the unused ciphertext restores the
/// exact pre-publication ownership state. `.publicationAlreadyConsumed` is
/// the one case in which abort is unsafe and therefore refused here even
/// though the adoption result itself carries no owner movement.
public func abortUnconsumedSwapPublication(
  ledger: inout SwapLedger,
  publication: SwapPublication,
  adoption: CompressedSwapAdoption
) -> SwapPublicationAbortReport {
  var report = SwapPublicationAbortReport()
  switch adoption {
  case .adopted:
    // There is nothing to abort: the slot is object backing now.
    break
  case .publicationAlreadyConsumed:
    report.leftConsumed = true
  case .invalidPublication:
    report.invalidPublicationEvidence = true
  case .invalidCompressedBacking, .referenceCapacity:
    if abandonSwapPublication(ledger: &ledger, publication: publication) {
      report.abandoned = true
    } else {
      report.abandonRefused = true
    }
  }
  return report
}
