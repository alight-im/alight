import TarwinMM
import TarwinMMVirt

// Demand-zero fill, copy-on-write and private-file copies, pager reads and
// pager write upgrades in depth. The fault director decides which backing
// operation one fault needs; tarwin-mm owns the object-space mechanism that
// performs it. This file is the join between those two exact authorities
// for every operation that is not a compressed or swapped restoration
// (RestoreHandoff owns those two). It does not reimplement materialization,
// copying or lease installation: it validates that the backing the fault
// admitted is still the backing the memory owner holds, invokes the memory
// owner's complete fault resolution path, and answers the exact completion
// evidence the director's honesty contract requires.
//
// The validation order is the correctness contract, exactly as in
// restoration:
//
// 1. the memory owner's current backing identity must equal the identity
//    the fault admission was opened for, in storage key and in object-entry
//    evidence. A mismatch means another mutation won the backing epoch
//    while this operation was outstanding;
// 2. the backing class must be the one `operation` can consume: zero fill
//    needs a demand-zero hole, a copy needs shared or file-cache backing,
//    a write upgrade needs a read lease;
// 3. a replacement-producing operation must find a free ordinary frame
//    before it starts: tarwin-mm's boolean resolution intentionally does
//    not distinguish a full frame allocator from corrupt backing, while
//    the director must — `.noMemory` waits for reclamation and `.failed`
//    is backing corruption or invalidated coordination evidence;
// 4. only after successful resolution is the backing re-read. The
//    completion carries the exact replacement or lease identity the
//    director must admit for publication.
//
// Memory tags are logical object-page state. File-cache storage is never
// tagged, copies carry the source page's tag state with the copied bytes
// and zero initialization produces that same logical state, so the
// completion echoes the snapshot tag evidence the fault lookup joined
// from heap policy rather than regenerating or dropping it.

/// Execute the backing half of one `.none`, `.zeroFill`, `.copyOnWrite`,
/// `.copyPrivateFile`, `.pagerRead` or `.pagerWriteUpgrade` fault through
/// the memory composition and form its director completion. Compressed
/// and swapped restoration are a different data path with different
/// validation; they belong to `executeVirtRestoreCompletion` and are
/// refused here.
///
/// `writable` is the fault's own access: copies and write upgrades can only
/// ever serve a write fault, and the memory owner's resolution publishes
/// exactly the access it is given. `tagged` is the logical memory-tag state
/// the fault lookup's snapshot carried for this object page. `object` and
/// `page` are the logical entry the fault lookup used; they may be a
/// shared-slice alias, exactly as in restoration.
public func executeVirtBackingOperationCompletion(
  composition: borrowing MemoryComposition,
  object: MemoryObjectHandle,
  page: Int,
  expectedIdentity: VirtBackingIdentity,
  operation: VirtBackingOperation,
  writable: Bool,
  tagged: Bool,
  placement: LargePagePlacement? = nil,
  fileReadAhead: FileReadAheadContext? = nil
) -> VirtBackingCompletion {
  switch operation {
  case .decompress, .swapIn:
    // Restoration validates compressed and swap storage generations through
    // its own data path; routing one here would misclassify the backing.
    return .failed
  case .none, .zeroFill, .copyOnWrite, .copyPrivateFile, .pagerRead, .pagerWriteUpgrade:
    break
  }
  // Copies and write upgrades exist only because a write fault needs them.
  // Serving one for a non-write access is invalid composition, not backing
  // corruption, but the only honest refusal the completion type carries is
  // failure — the planner never emits this combination.
  switch operation {
  case .copyOnWrite, .copyPrivateFile, .pagerWriteUpgrade:
    guard writable else { return .failed }
  case .none, .zeroFill, .pagerRead, .decompress, .swapIn:
    break
  }
  guard let before = composition.objects.backingIdentity(of: object, page: page)
  else { return .failed }
  let beforeIdentity = virtBackingIdentity(of: before, object: object, page: page)
  // Backing equality is intentionally only storage-key equality, exactly as
  // in restoration: shared slices can make two logical entries reach one
  // frame or lease, and only the entry admitted by the fault lookup may
  // drive this mutation.
  guard beforeIdentity == expectedIdentity,
    beforeIdentity.object == expectedIdentity.object,
    beforeIdentity.page == expectedIdentity.page
  else { return .failed }

  // The operation's class validation. Each accepted state is exactly the
  // backing the planner can have classified for it; anything else means the
  // memory owner's evidence and the director's plan disagree, which no
  // storage operation may paper over.
  switch operation {
  case .none:
    // A no-op backing step is the plan for backing already correct for the
    // fault's access: resident frames and present pager leases. A hole,
    // compressed block or swap generation can never be classified this way.
    guard before.storage == .residentFrame || before.storage == .fileLease
    else { return .failed }
  case .zeroFill:
    guard before.storage == .demandZero else { return .failed }
  case .copyOnWrite:
    // Copy-on-write is ownership, not a backing class: the frame is resident
    // and shared. An exclusive frame needs no copy and is never planned one.
    guard before.storage == .residentFrame, !before.exclusive else { return .failed }
  case .copyPrivateFile:
    // The private write snapshots the cache page whether the lease has been
    // pinned already or the page is still a hole the pager must supply.
    guard before.storage == .fileLease || before.storage == .fileHole
    else { return .failed }
  case .pagerRead:
    // A read fault on a hole, or the writable-lease arrival of a write fault
    // that found no lease to upgrade; an existing read lease simply keeps
    // the cache frame it already names.
    guard before.storage == .fileHole || before.storage == .fileLease
    else { return .failed }
  case .pagerWriteUpgrade:
    // The upgrade retargets exactly the read lease the fault classified.
    // A hole has no lease token to retarget; it is planned as a read.
    guard before.storage == .fileLease, !before.leaseWritable else { return .failed }
  case .decompress, .swapIn:
    return .failed
  }

  if operation == .none {
    // Validation above is the whole operation: the backing the fault
    // admitted is present and untouched. `.resolvedUnchanged` is honest
    // only because nothing ran that could have altered storage or lease.
    // Present backing needs no backing providers at all, so this answers
    // before the provider binding is required.
    return .resolvedUnchanged
  }

  guard let providers = composition.backingProviders else { return .failed }

  // Replacement-producing operations consume one free ordinary frame.
  // Checking before resolution is what lets the director distinguish
  // reclamation pressure from corruption: the memory owner's resolution
  // answers one boolean for both.
  switch operation {
  case .zeroFill, .copyOnWrite, .copyPrivateFile:
    guard composition.objects.freeOrdinaryPages() != 0 else { return .noMemory }
  case .none, .pagerRead, .pagerWriteUpgrade, .decompress, .swapIn:
    break
  }

  let resolution = unsafe composition.objects.resolveFault(
    object, page: page, writable: writable,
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
    fileReadAhead: fileReadAhead,
    placement: placement)
  guard resolution != .exception else { return .failed }

  guard let after = composition.objects.backingIdentity(of: object, page: page)
  else {
    // Successful resolution is a memory-owner mutation. Correct serialized
    // use cannot then lose the object entry; treating that as an ordinary
    // operation failure would falsely tell the director that the old
    // backing survived.
    preconditionFailure("resolved backing must remain inspectable")
  }
  let replacement = virtBackingIdentity(of: after, object: object, page: page)

  switch operation {
  case .zeroFill, .copyOnWrite, .copyPrivateFile:
    guard after.storage == .residentFrame, after.frame >= 0 else {
      preconditionFailure("replacement backing must be a resident frame")
    }
    precondition(replacement.valid && replacement.object == expectedIdentity.object
      && replacement.page == expectedIdentity.page)
    return .resolvedWithoutLease(replacement, tags: tagged)
  case .pagerRead, .pagerWriteUpgrade:
    // File-cache storage itself is never a tagged heap page, so the lease
    // completion carries false exactly as the director's contract requires.
    guard after.storage == .fileLease, after.leaseToken != 0, after.leasePhysical != 0
    else {
      preconditionFailure("a resolved pager operation must hold its lease")
    }
    if operation == .pagerWriteUpgrade {
      guard after.leaseWritable else {
        preconditionFailure("a resolved write upgrade must hold writable authority")
      }
    }
    let lease = VirtPagerLease(
      token: after.leaseToken, physical: after.leasePhysical,
      write: after.leaseWritable, dirty: after.leaseDirty)
    return .resolvedWithLease(replacement, lease, tags: false)
  case .none, .decompress, .swapIn:
    preconditionFailure("unreachable operation after the validation above")
  }
}

/// Start and finish one backing operation offered by the fault director,
/// for every operation class that is not compressed or swapped restoration.
/// This synchronous composition is correct under the same condition as
/// `performVirtBackingRestoration`: the caller performs the operation
/// inside the same memory-owner serialization as cancellation, so either
/// `backingOperationStarted` wins and exactly one honest completion reaches
/// `finishBacking`, or cancellation already won and nil is answered without
/// touching backing storage.
///
/// Pager operations whose pin or upgrade leaves the memory-owner
/// serialization do not use this wrapper: validation of the admitted
/// backing generation belongs at the re-entry edge through
/// `executeVirtBackingOperationCompletion`, exactly as restoration's
/// asynchronous shape does.
public func performVirtBackingOperation(
  director: borrowing VirtFaultDirector,
  transaction: VirtFaultTransactionHandle,
  composition: borrowing MemoryComposition,
  object: MemoryObjectHandle,
  page: Int,
  expectedIdentity: VirtBackingIdentity,
  operation: VirtBackingOperation,
  writable: Bool,
  tagged: Bool,
  mappingEpoch: UInt64,
  placement: LargePagePlacement? = nil,
  fileReadAhead: FileReadAheadContext? = nil
) -> VirtBackingAdvance? {
  switch operation {
  case .decompress, .swapIn:
    return nil
  case .none, .zeroFill, .copyOnWrite, .copyPrivateFile, .pagerRead, .pagerWriteUpgrade:
    break
  }
  guard director.backingOperationStarted(transaction) else { return nil }
  let completion = executeVirtBackingOperationCompletion(
    composition: composition, object: object, page: page,
    expectedIdentity: expectedIdentity, operation: operation,
    writable: writable, tagged: tagged, placement: placement,
    fileReadAhead: fileReadAhead)
  return director.finishBacking(
    transaction, completion: completion, mappingEpoch: mappingEpoch)
}
