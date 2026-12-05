import TarwinMM
import TarwinMMVirt

// Compressed and swapped backing restoration in depth. The fault director
// decides that a compressed or swapped page must become resident before a
// translation may be published; tarwin-mm owns the restoration mechanism and
// the compressed-pool, swap-ledger, encryption-key and scratch ownership it
// needs. This file is the join between those two exact authorities. It does
// not reimplement decompression or swap-in: it validates that the backing the
// fault admitted is still the backing the memory owner holds, invokes the
// memory owner's complete fault restoration path, and then answers the exact
// replacement identity evidence the director's honest-completion contract
// requires. The director opens a restoration transfer when the fault begins,
// so neither swap-out, recompression nor a second restoration can consume or
// reuse the source backing while this operation's data path is outstanding.

/// Execute the backing half of one `.decompress` or `.swapIn` fault through
/// the memory composition and form its director completion.
///
/// The validation order is part of the correctness contract:
///
/// 1. the memory owner's current backing identity must equal the identity
///    the fault admission was opened for. A mismatch means another mutation
///    won the backing epoch while this operation was outstanding; the
///    operation must not consume storage belonging to a different generation;
/// 2. the backing class must be the one `operation` names. `.decompress`
///    consumes compressed storage and `.swapIn` consumes one swap generation;
/// 3. an ordinary frame must exist before the operation starts. tarwin-mm's
///    boolean restoration result intentionally does not distinguish a full
///    frame allocator from corrupt backing, while the director must —
///    `.noMemory` waits for reclamation and `.failed` is backing corruption
///    or invalidated coordination evidence;
/// 4. only after successful restoration is the resident backing re-read.
///    The completion carries the replacement's exact resident-frame identity.
///
/// Memory tags are logical object-page state. Compression and swap store a
/// tagged logical frame and restoration installs those tags on the resident
/// frame, so the completion reports the pre-restoration tag state rather than
/// the resident backing identity's storage-level `tagged` bit (which is false
/// precisely because the tags now live in the frame rather than in serialized
/// backing storage).
///
/// `object` and `page` are the logical entry the fault lookup used. They may
/// be a shared-slice alias: tarwin-mm's complete fault path resolves the
/// alias to the backing owner before restoring, and the before/after identity
/// snapshots are taken through the same logical entry so equality remains the
/// exact backing key the director admitted.
public func executeVirtRestoreCompletion(
  composition: borrowing MemoryComposition,
  object: MemoryObjectHandle,
  page: Int,
  expectedIdentity: VirtBackingIdentity,
  operation: VirtBackingOperation,
  placement: LargePagePlacement? = nil
) -> VirtBackingCompletion {
  guard operation == .decompress || operation == .swapIn,
    let providers = composition.backingProviders
  else { return .failed }
  guard let before = composition.objects.backingIdentity(of: object, page: page)
  else { return .failed }
  let beforeIdentity = virtBackingIdentity(of: before, object: object, page: page)
  // Backing equality is intentionally only storage-key equality. Restoration
  // also needs the exact object entry evidence: shared slices can make two
  // logical entries reach one compressed block or swap generation, and only
  // the entry admitted by the fault lookup may drive this mutation.
  guard beforeIdentity == expectedIdentity,
    beforeIdentity.object == expectedIdentity.object,
    beforeIdentity.page == expectedIdentity.page
  else { return .failed }
  switch operation {
  case .decompress:
    guard before.storage == .compressedBlock else { return .failed }
  case .swapIn:
    guard before.storage == .swapSlot else { return .failed }
  case .none, .zeroFill, .copyOnWrite, .copyPrivateFile, .pagerRead, .pagerWriteUpgrade:
    return .failed
  }
  guard composition.objects.freeOrdinaryPages() != 0 else { return .noMemory }

  let resolution = unsafe composition.objects.resolveFault(
    object, page: page, writable: false,
    frameScratch: providers.frameScratch,
    compressedPool: &providers.compressedPool.pointee,
    ledger: &providers.swapLedger.pointee,
    key: providers.swapKey.pointee,
    swapInput: providers.swapInput,
    compressedScratch: providers.compressedScratch,
    nonceScratch: providers.nonceScratch,
    pinFilePage: providers.pinFilePage,
    unpinFilePage: providers.unpinFilePage,
    upgradeFilePage: providers.upgradeFilePage,
    placement: placement)
  guard resolution != .exception else { return .failed }

  guard let after = composition.objects.backingIdentity(of: object, page: page),
    after.storage == .residentFrame, after.frame >= 0
  else {
    // Successful restoration is a memory-owner mutation. Correct serialized
    // use cannot then lose the object entry or leave it nonresident; treating
    // that as an ordinary operation failure would falsely tell the director
    // that the old compressed or swap backing survived.
    preconditionFailure("restored backing must remain inspectable as a resident frame")
  }
  let replacement = virtBackingIdentity(of: after, object: object, page: page)
  precondition(replacement.valid && replacement.object == expectedIdentity.object
    && replacement.page == expectedIdentity.page)
  return .resolvedWithoutLease(replacement, tags: before.tagged)
}

/// Start and finish one compressed or swapped backing restoration offered by
/// the fault director. This synchronous composition is correct when the
/// caller performs restoration inside the same memory-owner serialization as
/// cancellation: either `backingOperationStarted` wins and exactly one honest
/// completion reaches `finishBacking`, or cancellation already won and nil is
/// answered without touching backing storage.
///
/// Integrations whose swap input leaves the memory-owner serialization use
/// `executeVirtRestoreCompletion` at the re-entry edge instead: validation of
/// the admitted backing generation belongs there, after the operation's data
/// path has returned to the owner. That asynchronous shape is correct only
/// because the director's restoration transfer keeps the source backing epoch
/// owned for the whole data path.
public func performVirtBackingRestoration(
  director: borrowing VirtFaultDirector,
  transaction: VirtFaultTransactionHandle,
  composition: borrowing MemoryComposition,
  object: MemoryObjectHandle,
  page: Int,
  expectedIdentity: VirtBackingIdentity,
  operation: VirtBackingOperation,
  mappingEpoch: UInt64,
  placement: LargePagePlacement? = nil
) -> VirtBackingAdvance? {
  guard operation == .decompress || operation == .swapIn,
    director.backingOperationStarted(transaction)
  else { return nil }
  let completion = executeVirtRestoreCompletion(
    composition: composition, object: object, page: page,
    expectedIdentity: expectedIdentity, operation: operation,
    placement: placement)
  return director.finishBacking(
    transaction, completion: completion, mappingEpoch: mappingEpoch)
}
