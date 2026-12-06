import TarwinMM

private enum VirtFaultTransactionState: UInt8 {
  case awaitingRevocation = 1
  case awaitingBacking = 2
  case awaitingPublication = 3
}

/// Caller-owned storage of one in-flight CPU or device fault transaction.
/// The fixed transaction table is what lets backing I/O leave and re-enter
/// the serialized memory owner without allocating closure state or losing
/// the exact fault classification.
public struct VirtFaultTransactionRecord {
  fileprivate var active = false
  fileprivate var state = VirtFaultTransactionState.awaitingBacking
  fileprivate var generation: UInt64 = 0
  fileprivate var request = VirtFaultRequest(
    consumer: .cpu(addressSpace: 0), address: 0, access: .read, origin: .user,
    cause: .translation, userBits: 0, pageSize: 0, architecture: .x64)
  fileprivate var backing = VirtBackingSnapshot(
    identity: .inactive, kind: .hole, exclusive: false)
  fileprivate var revocation = VirtRevocationScope.none
  /// Resume state of this transaction's bounded revocation drain. It lives
  /// in the fixed transaction record because revocation can span several
  /// quanta while backing I/O has not started; resetting the record for a
  /// retry, cancellation or completion automatically abandons the scan.
  fileprivate var revocationCursor = VirtTranslationRevocationCursor()
  fileprivate var operation = VirtBackingOperation.none
  fileprivate var publication = VirtPublication(permission: .readOnly, cachePolicy: .writeBack)
  fileprivate var mappingEpoch: UInt64 = 0
  /// Teardown has revoked this consumer's authority to receive a new
  /// translation. A backing operation already admitted still finishes its
  /// object/backing handoff exactly, but the result never reaches publication.
  fileprivate var cancelRequested = false
  /// True only after the caller owns the backing operation asynchronously.
  /// Until then cancellation can still withdraw the offered operation without
  /// needing a completion. This separates "restore step returned" from
  /// "storage operation is in flight".
  fileprivate var backingStarted = false
  fileprivate var mutation: VirtBackingMutation? = nil
  /// Reverse-index capacity owned by this transaction while the translation
  /// owner is publishing. It is not a live relation until backing admission
  /// and publication both succeed.
  fileprivate var reservedShare: VirtShareHandle? = nil
  /// Shared-virtual-addressing device faults write the process page table the
  /// processor itself can subsequently use. That table entry is a CPU consumer
  /// independent of the device's PRI/ATS response or ATC lifetime, so its
  /// reverse-index capacity is reserved separately even though one joint
  /// publication operation makes both relations visible.
  fileprivate var reservedCompanionShare: VirtShareHandle? = nil
  /// Backing-ledger capacity and lease ownership proved before publication.
  /// It does not count a consumer; the count moves only in finishPublication.
  fileprivate var admissionHandoff: VirtHandoffHandle? = nil
  /// The backing-ledger admission of the shared-table CPU companion described
  /// at `reservedCompanionShare`. Device relations never represent the CPU's
  /// independent lifetime: unbinding or invalidating a PASID cannot withdraw
  /// authority already present in the process's own page tables.
  fileprivate var companionAdmissionHandoff: VirtHandoffHandle? = nil
  /// Intrusive in-flight-fault chain of this transaction's consumer. The
  /// bucket-head word is fixed index storage rather than transaction payload,
  /// exactly as in the share index, so it survives release and reuse of the
  /// record whose slot happens to hold the head.
  fileprivate var consumerLinked = false
  fileprivate var consumerPrevious = -1
  fileprivate var consumerNext = -1
  fileprivate var consumerBucketHead = -1
  fileprivate var freeNext = -1
  public init() {}
}

public struct VirtFaultTransactionHandle: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64
}

public struct VirtFaultTransactionIndexState {
  public fileprivate(set) var freeHead = -1
  public fileprivate(set) var activeCount = 0
  /// Consumer-chain nodes inspected by the most recent teardown
  /// cancellation. This is scale evidence: cancellation cost follows the
  /// target consumer's hash chain rather than the whole transaction table.
  public fileprivate(set) var lastCancellationProbeCount = 0
  public init() {}
}

public enum VirtFaultStep: Equatable, Sendable {
  /// Revoke the translations of this scope, normally through bounded
  /// `executeTranslationRevocationBatch` quanta. The backing operation may
  /// start only after every one has been removed and `finishRevocation` has
  /// proved the scoped backing-consumer count empty.
  case revokeTranslations(VirtBackingIdentity, VirtRevocationScope)
  /// Run the backing operation under the memory object's backing ownership.
  case restoreBacking(VirtBackingOperation, VirtBackingIdentity)
  /// Publish exactly the faulting page's translation, then answer through
  /// `finishPublication`. The publication and answer are one serialized
  /// critical section with unmap/protect teardown: that is what makes the
  /// mapping-generation proof at backing completion sufficient. Large-page
  /// merging remains the translation owner's separate decision after this
  /// base-page publication.
  case publish(VirtBackingIdentity, VirtPublication)
  case terminal(VirtFaultTerminal)
  case completed
}

public enum VirtFaultStart: Equatable, Sendable {
  case terminal(VirtFaultTerminal)
  case transaction(VirtFaultTransactionHandle, VirtFaultStep)
}

public enum VirtBackingCompletion: Equatable, Sendable {
  /// The operation did not alter backing ownership. For a file operation the
  /// prior lease remains the lease; for anonymous resident memory there is no
  /// lease to alter.
  case resolvedUnchanged
  /// The operation replaced backing with ordinary resident memory and no
  /// pager lease survives on the object entry. The identity is the exact new
  /// backing storage; it normally differs from the copy-on-write, compressed,
  /// swap or demand-zero placeholder being replaced. `tags` is the logical
  /// memory-tag state of the replacement page.
  case resolvedWithoutLease(VirtBackingIdentity, tags: Bool)
  /// The pager supplied or upgraded exactly this lease for this exact backing.
  /// File-cache storage itself is not a tagged heap page, so `tags` must be
  /// false for pager completions.
  case resolvedWithLease(VirtBackingIdentity, VirtPagerLease, tags: Bool)
  /// No frame was available. The mutation was not performed and the fault may
  /// wait for reclamation; the old backing and lease are unchanged.
  case noMemory
  /// The backing operation failed before changing the object entry. The old
  /// backing and lease are unchanged.
  case failed
}

public struct VirtBackingAdvance: Equatable, Sendable {
  public let step: VirtFaultStep
  /// The storage handoff produced by a successful mutating backing operation.
  /// A lease inside it may be unpinned now; the caller must not unpin before
  /// this point even though it performed revocation earlier.
  public let handoff: VirtBackingRelease?

  public init(step: VirtFaultStep, handoff: VirtBackingRelease?) {
    self.step = step
    self.handoff = handoff
  }
}

/// Exact accounting of one in-place scoped protection revocation. `relations`
/// is the number of still-indexed translations whose authority bits changed;
/// the two authority counts are relations, not extra consumers. A nonzero
/// `handoffRefusals` means the reverse index and backing ledger were already
/// inconsistent and is coordination-invariant evidence, never a count of
/// translations that may be ignored.
public struct VirtProtectionRevocationReport: Equatable, Sendable {
  public var relations = 0
  public var writeRevoked = 0
  public var executeRevoked = 0
  public var handoffRefusals = 0

  public init() {}
}

/// The fixed-capacity fault coordinator. It composes three pieces of exact
/// state: the fault transaction, the reverse share index, and the backing
/// handoff ledger. It deliberately does not look inside memory objects or
/// write page-table entries: TarwinMM remains the backing authority and the
/// architecture translation owner remains the publication authority. This
/// director is the ordering proof between them.
public struct VirtFaultDirector: ~Copyable {
  private let transactions: VirtRecordTable<VirtFaultTransactionRecord>
  private let transactionState: VirtRecordCell<VirtFaultTransactionIndexState>
  public let shares: VirtShareIndex
  public let handoffs: VirtHandoffLedger

  // Invariant: the transaction storage passed in is the caller's: initialized
  // for its whole count, kept allocated and reached through nothing else while
  // this structure is used (the initializer's contract). The share and handoff
  // indexes carry their own equivalent storage contracts.
  public init(
    transactions: UnsafeMutableBufferPointer<VirtFaultTransactionRecord>,
    transactionState: UnsafeMutablePointer<VirtFaultTransactionIndexState>,
    shares: consuming VirtShareIndex, handoffs: consuming VirtHandoffLedger
  ) {
    for slot in transactions.indices {
      let generation = unsafe transactions[slot].generation
      let consumerHead = unsafe transactions[slot].consumerBucketHead
      unsafe transactions[slot] = VirtFaultTransactionRecord()
      unsafe transactions[slot].generation = generation
      unsafe transactions[slot].consumerBucketHead = consumerHead
      unsafe transactions[slot].freeNext = slot + 1 == transactions.count ? -1 : slot + 1
    }
    unsafe transactionState.pointee = VirtFaultTransactionIndexState()
    unsafe transactionState.pointee.freeHead = transactions.isEmpty ? -1 : 0
    self.transactions = unsafe VirtRecordTable(transactions)
    self.transactionState = unsafe VirtRecordCell(transactionState)
    self.shares = shares
    self.handoffs = handoffs
  }

  private func valid(_ handle: VirtFaultTransactionHandle) -> Bool {
    transactions.indices.contains(handle.slot) && transactions[handle.slot].active
      && transactions[handle.slot].generation == handle.generation
  }

  private func handle(_ slot: Int) -> VirtFaultTransactionHandle {
    VirtFaultTransactionHandle(slot: slot, generation: transactions[slot].generation)
  }

  private func consumerBucket(_ consumer: VirtConsumer) -> Int? {
    guard !transactions.isEmpty, consumer.valid else { return nil }
    return Int(virtAvalanche(virtConsumerChainHash(consumer)) % UInt64(transactions.count))
  }

  private func linkConsumer(_ slot: Int) {
    guard let bucket = consumerBucket(transactions[slot].request.consumer) else { return }
    let old = transactions[bucket].consumerBucketHead
    transactions[slot].consumerPrevious = -1
    transactions[slot].consumerNext = old
    transactions[slot].consumerLinked = true
    if old >= 0 { transactions[old].consumerPrevious = slot }
    transactions[bucket].consumerBucketHead = slot
  }

  private func unlinkConsumer(_ slot: Int) {
    guard transactions[slot].consumerLinked,
      let bucket = consumerBucket(transactions[slot].request.consumer)
    else { return }
    let previous = transactions[slot].consumerPrevious
    let next = transactions[slot].consumerNext
    if previous >= 0 {
      transactions[previous].consumerNext = next
    } else {
      transactions[bucket].consumerBucketHead = next
    }
    if next >= 0 { transactions[next].consumerPrevious = previous }
    transactions[slot].consumerLinked = false
    transactions[slot].consumerPrevious = -1
    transactions[slot].consumerNext = -1
  }

  private func releaseTransaction(_ slot: Int) {
    // Removal from the consumer chain precedes overwriting the request that
    // keys it. The bucket-head word is captured after unlinking because the
    // released slot may itself hold the head whose value just changed.
    unlinkConsumer(slot)
    // Every path that releases a transaction without a successful publish
    // still owes the ledger its begin-time admission. The success path clears
    // the field when publication converts the admission into a consumer, so
    // withdrawal here is exactly the unfinished faults, never double-counted.
    if let admission = transactions[slot].admissionHandoff {
      _ = handoffs.withdrawAdmission(admission)
    }
    if let admission = transactions[slot].companionAdmissionHandoff {
      _ = handoffs.withdrawAdmission(admission)
    }
    let generation = transactions[slot].generation
    let consumerHead = transactions[slot].consumerBucketHead
    transactions[slot] = VirtFaultTransactionRecord()
    transactions[slot].generation = generation
    transactions[slot].consumerBucketHead = consumerHead
    transactions[slot].freeNext = transactionState.pointee.freeHead
    transactionState.pointee.freeHead = slot
    transactionState.pointee.activeCount -= 1
  }

  /// Whether the operation publishes the same backing frame it classified.
  /// Only these operations need the backing epoch admitted when the fault
  /// begins: their publication target exists before the backing operation
  /// runs, so a storage handoff of that backing can complete while their I/O
  /// is in flight. Replacement-producing operations publish storage that did
  /// not exist in the object before their own completion, so publication of
  /// the replacement takes its admission when the replacement is known. The
  /// compressed or swap backing they consume still receives a transfer: that
  /// is what keeps swap-out, recompression or slot reuse from taking the old
  /// storage while restoration I/O is in flight.
  private func operationPublishesClassifiedBacking(_ operation: VirtBackingOperation) -> Bool {
    switch operation {
    case .none, .pagerRead, .pagerWriteUpgrade: return true
    case .zeroFill, .copyOnWrite, .copyPrivateFile, .decompress, .swapIn: return false
    }
  }

  /// The independent CPU relation created when an SVA device publication
  /// writes a process page table. `VirtConsumer` intentionally keeps CPU and
  /// device consumers distinct: a PASID retirement or ATC invalidation is not
  /// evidence that the processor's own table entry and possible cached copy
  /// are gone. CPU faults have no companion because their only consumer is
  /// already the CPU relation.
  private func sharedTableCompanion(of consumer: VirtConsumer) -> VirtConsumer? {
    switch consumer.kind {
    case .cpu:
      return nil
    case .devicePageRequest, .deviceTranslatedAccess:
      return .cpu(addressSpace: consumer.addressSpace)
    }
  }

  private func mutation(for operation: VirtBackingOperation) -> VirtBackingMutation? {
    switch operation {
    case .copyOnWrite: return .copyOnWrite
    case .copyPrivateFile: return .privateFileCopy
    case .pagerWriteUpgrade: return .fileWriteUpgrade
    case .decompress: return .decompressionRestore
    case .swapIn: return .swapInRestore
    case .none, .zeroFill, .pagerRead: return nil
    }
  }

  private func backingFailureTerminal(_ request: VirtFaultRequest) -> VirtFaultTerminal {
    let exception = VirtFaultException(kind: .backingFailure, address: request.address)
    return request.origin == .kernelUserCopy ? .copyFault(exception) : .exception(exception)
  }

  private func transferFailure(_ identity: VirtBackingIdentity) -> VirtFaultTerminal {
    guard handoffs.snapshot(of: identity) != nil else { return .configurationExhausted }
    return .retry
  }

  /// Enter a decoded CPU or device fault. The mapping lookup is a snapshot
  /// produced by the serialized address-space owner. If the plan mutates or
  /// upgrades backing, handoff admission is closed before the first step is
  /// returned, so no new consumer can be published while revocation is in
  /// progress. A fault that will publish the backing it classified takes its
  /// ledger admission now, before any backing I/O may leave the memory owner's
  /// serialization: the admission handle's generation is the epoch proof that
  /// lets publication refuse storage whose handoff completed while the fault
  /// was in flight, retrying the access as a fresh fault instead of mapping
  /// storage the object no longer owns.
  public borrowing func begin(
    _ request: VirtFaultRequest, lookup: VirtMappingLookup
  ) -> VirtFaultStart {
    switch planVirtFault(request, lookup: lookup) {
    case .terminal(let terminal):
      return .terminal(terminal)
    case .resolve(let plan):
      let mutation = mutation(for: plan.operation)
      // The admission precedes the transfer request: an admission can open
      // only while the epoch is open, and a shared-file write upgrade closes
      // admission for its own backing. Admissions never block transfers, so
      // taking it first costs the mutation nothing.
      var admission: VirtHandoffHandle? = nil
      var companionAdmission: VirtHandoffHandle? = nil
      if operationPublishesClassifiedBacking(plan.operation) {
        guard let opened = handoffs.openForPublication(
          plan.backing.identity, kind: plan.backing.kind, lease: plan.backing.lease)
        else {
          return .terminal(handoffAdmissionFailure(plan.backing.identity))
        }
        admission = opened
        if sharedTableCompanion(of: request.consumer) != nil {
          guard let companionOpened = handoffs.openForPublication(
            plan.backing.identity, kind: plan.backing.kind, lease: plan.backing.lease)
          else {
            _ = handoffs.withdrawAdmission(opened)
            return .terminal(handoffAdmissionFailure(plan.backing.identity))
          }
          companionAdmission = companionOpened
        }
      }

      if let mutation {
        let status = handoffs.requestTransfer(
          plan.backing.identity, kind: plan.backing.kind, lease: plan.backing.lease,
          mutation: mutation)
        switch status {
        case .ready, .revokeRequired:
          break
        case .conflict:
          if let admission { _ = handoffs.withdrawAdmission(admission) }
          if let companionAdmission { _ = handoffs.withdrawAdmission(companionAdmission) }
          return .terminal(.retry)
        case .invalid:
          if let admission { _ = handoffs.withdrawAdmission(admission) }
          if let companionAdmission { _ = handoffs.withdrawAdmission(companionAdmission) }
          return .terminal(transferFailure(plan.backing.identity))
        }
      }

      let slot = transactionState.pointee.freeHead
      guard slot >= 0, transactions.indices.contains(slot), !transactions[slot].active,
        transactionState.pointee.activeCount < transactions.count,
        transactions[slot].generation != .max
      else {
        if let admission {
          _ = handoffs.withdrawAdmission(admission)
        }
        if let companionAdmission {
          _ = handoffs.withdrawAdmission(companionAdmission)
        }
        if let mutation {
          _ = handoffs.cancelTransfer(plan.backing.identity, mutation: mutation)
        }
        return .terminal(.configurationExhausted)
      }
      transactionState.pointee.freeHead = transactions[slot].freeNext
      transactions[slot].freeNext = -1
      transactions[slot].generation += 1
      transactions[slot].active = true
      transactions[slot].request = request
      transactions[slot].backing = plan.backing
      transactions[slot].revocation = plan.revocation
      transactions[slot].operation = plan.operation
      transactions[slot].publication = plan.publication
      transactions[slot].mappingEpoch = plan.mappingEpoch
      transactions[slot].mutation = mutation
      transactions[slot].admissionHandoff = admission
      transactions[slot].companionAdmissionHandoff = companionAdmission
      transactions[slot].state = plan.revocation == .none ? .awaitingBacking : .awaitingRevocation
      transactionState.pointee.activeCount += 1
      linkConsumer(slot)
      let first: VirtFaultStep = plan.revocation == .none
        ? .restoreBacking(plan.operation, plan.backing.identity)
        : .revokeTranslations(plan.backing.identity, plan.revocation)
      return .transaction(handle(slot), first)
    }
  }

  /// Execute one bounded revocation batch of this transaction's exact
  /// backing identity and scope through the cursor stored in its fixed
  /// transaction record. Repeated quanta resume after the first unexamined
  /// chain node instead of rewalking non-target translations already passed
  /// by earlier batches. Nil means the handle is stale or the transaction is
  /// not awaiting revocation; the caller must treat that as a coordination
  /// invariant failure, exactly as it treats an invalid `finishRevocation`.
  public borrowing func executeTranslationRevocationBatch(
    _ handle: VirtFaultTransactionHandle,
    invalidate: (VirtShareEntry) -> Bool
  ) -> VirtTranslationRevocationBatchReport? {
    guard valid(handle), transactions[handle.slot].state == .awaitingRevocation else {
      return nil
    }
    return executeTranslationRevocationBatch(
      transactions[handle.slot].backing.identity,
      scope: transactions[handle.slot].revocation,
      cursor: &transactions[handle.slot].revocationCursor,
      invalidate: invalidate)
  }

  /// The backing operation may proceed after the caller has invalidated every
  /// translation enumerated for the transaction's scope. Completion is proved
  /// through the handoff ledger's exact scoped consumer counts, which are
  /// maintained in the same serialized operations as reverse-index publication
  /// and removal; it is never a count trusted back from the translation owner
  /// and never another walk of sharing fan-out.
  public borrowing func finishRevocation(
    _ handle: VirtFaultTransactionHandle, complete: Bool
  ) -> VirtFaultStep {
    guard valid(handle), transactions[handle.slot].state == .awaitingRevocation else {
      return .terminal(.tablesRefused)
    }
    let slot = handle.slot
    let identity = transactions[slot].backing.identity
    let scope = transactions[slot].revocation
    if !complete {
      if let mutation = transactions[slot].mutation {
        _ = handoffs.cancelTransfer(identity, mutation: mutation)
      }
      releaseTransaction(slot)
      return .terminal(.tablesRefused)
    }
    if transactions[slot].cancelRequested {
      if let mutation = transactions[slot].mutation {
        _ = handoffs.cancelTransfer(identity, mutation: mutation)
      }
      releaseTransaction(slot)
      return .terminal(.retry)
    }
    let drained: Bool
    if let snapshot = handoffs.snapshot(of: identity),
      let mutation = transactions[slot].mutation,
      snapshot.mutation == mutation
    {
      drained = virtRevocationConsumerCount(snapshot, scope: scope) == 0
    } else {
      drained = false
    }
    guard drained else {
      if let mutation = transactions[slot].mutation {
        _ = handoffs.cancelTransfer(identity, mutation: mutation)
      }
      releaseTransaction(slot)
      return .terminal(.tablesRefused)
    }
    transactions[slot].state = .awaitingBacking
    return .restoreBacking(transactions[slot].operation, identity)
  }

  private func terminalAfterFailedBacking(_ slot: Int, _ terminal: VirtFaultTerminal) -> VirtBackingAdvance {
    if let mutation = transactions[slot].mutation {
      _ = handoffs.cancelTransfer(transactions[slot].backing.identity, mutation: mutation)
    }
    releaseTransaction(slot)
    return VirtBackingAdvance(step: .terminal(terminal), handoff: nil)
  }

  /// Mark that the caller has started the offered backing operation. The
  /// caller makes this transition in the same serialization as `cancelFaults`:
  /// either cancellation wins and the operation must never start, or start wins
  /// and the operation owes a completion whose backing handoff is exact.
  public borrowing func backingOperationStarted(
    _ handle: VirtFaultTransactionHandle
  ) -> Bool {
    guard valid(handle), transactions[handle.slot].state == .awaitingBacking,
      !transactions[handle.slot].cancelRequested
    else { return false }
    transactions[handle.slot].backingStarted = true
    return true
  }

  /// Record the result of the backing operation. The result's lease shape is
  /// checked against the operation: a private copy cannot silently retain a
  /// file lease, and a shared-file write cannot publish while still holding a
  /// read-only lease. A successful mutation completes the old backing's
  /// handoff before publication and returns exactly what may now be released.
  public borrowing func finishBacking(
    _ handle: VirtFaultTransactionHandle, completion: VirtBackingCompletion,
    mappingEpoch: UInt64
  ) -> VirtBackingAdvance {
    guard valid(handle), transactions[handle.slot].state == .awaitingBacking,
      transactions[handle.slot].backingStarted
    else {
      return VirtBackingAdvance(step: .terminal(.tablesRefused), handoff: nil)
    }
    let slot = handle.slot
    let request = transactions[slot].request
    switch completion {
    case .noMemory:
      return terminalAfterFailedBacking(slot, .waitForMemory)
    case .failed:
      return terminalAfterFailedBacking(slot, backingFailureTerminal(request))
    case .resolvedUnchanged, .resolvedWithoutLease, .resolvedWithLease:
      break
    }

    let operation = transactions[slot].operation
    let old = transactions[slot].backing
    var finalIdentity = old.identity
    var finalLease = old.lease
    var finalTagged = old.tagged
    var resultIsHonest = false
    switch completion {
    case .resolvedUnchanged:
      switch operation {
      case .none:
        resultIsHonest = true
      case .pagerRead:
        resultIsHonest = old.lease != nil
      case .pagerWriteUpgrade:
        resultIsHonest = old.lease?.write == true
      case .zeroFill, .copyOnWrite, .copyPrivateFile, .decompress, .swapIn:
        resultIsHonest = false
      }
    case .resolvedWithoutLease(let replacement, let tags):
      finalLease = nil
      finalIdentity = replacement
      finalTagged = tags
      switch operation {
      case .zeroFill, .copyOnWrite, .copyPrivateFile, .decompress, .swapIn:
        // Anonymous replacement memory carries the logical tag state of the
        // object page. Compression and swap preserve it; copies carry it with
        // the copied bytes; zero fill initializes that same tagged state.
        resultIsHonest = tags == old.tagged
      case .none:
        // An operation that changed nothing cannot discard a pager lease or
        // change memory-tag state.
        resultIsHonest = old.lease == nil && replacement == old.identity && tags == old.tagged
      case .pagerRead, .pagerWriteUpgrade:
        resultIsHonest = false
      }
    case .resolvedWithLease(let replacement, let lease, let tags):
      guard lease.valid else { break }
      finalLease = lease
      finalIdentity = replacement
      finalTagged = tags
      switch operation {
      case .pagerRead:
        resultIsHonest = !tags
      case .pagerWriteUpgrade:
        resultIsHonest = lease.write && replacement == old.identity && !tags
      case .none:
        // A no-op backing step does not create or replace lease ownership.
        resultIsHonest = false
      case .zeroFill, .copyOnWrite, .copyPrivateFile, .decompress, .swapIn:
        resultIsHonest = false
      }
    case .noMemory, .failed:
      resultIsHonest = false
    }
    // A completion may replace the storage key, never the logical object page
    // whose fault is being resolved. Mutating copies must name replacement
    // storage: reporting the old copy-on-write backing as the result would map
    // the new writable translation back onto storage still owned by sharers.
    if finalIdentity.object != old.identity.object || finalIdentity.page != old.identity.page
      || !finalIdentity.valid
    {
      resultIsHonest = false
    }
    if (operation == .copyOnWrite || operation == .copyPrivateFile)
      && finalIdentity == old.identity
    {
      resultIsHonest = false
    }
    guard resultIsHonest else {
      return terminalAfterFailedBacking(slot, backingFailureTerminal(request))
    }

    var handoff: VirtBackingRelease? = nil
    if let mutation = transactions[slot].mutation {
      guard let completed = handoffs.completeTransfer(old.identity, mutation: mutation) else {
        let request = transactions[slot].request
        releaseTransaction(slot)
        return VirtBackingAdvance(step: .terminal(backingFailureTerminal(request)), handoff: nil)
      }
      handoff = completed
    }

    if transactions[slot].cancelRequested || mappingEpoch != transactions[slot].mappingEpoch {
      // The backing operation's object mutation, if any, was real and its
      // handoff remains releaseable, but consumer teardown or a mapping change
      // has withdrawn authority for the virtual translation that asked for it.
      releaseTransaction(slot)
      return VirtBackingAdvance(step: .terminal(.retry), handoff: handoff)
    }

    var kind = old.kind
    var exclusive = old.exclusive
    switch operation {
    case .zeroFill, .copyOnWrite, .copyPrivateFile:
      kind = .resident
      exclusive = true
    case .decompress, .swapIn:
      kind = .resident
    case .none, .pagerRead, .pagerWriteUpgrade:
      break
    }
    let finalBacking = VirtBackingSnapshot(
      identity: finalIdentity, kind: kind, exclusive: exclusive, lease: finalLease,
      cachePolicy: old.cachePolicy, tagged: finalTagged)
    // Publication must already be representable in both ownership indexes.
    // Once the translation owner is told to publish, a capacity failure could
    // otherwise leave a live CPU or device translation that copy-on-write and
    // backing transfer revocation cannot enumerate. The backing operation is
    // complete at this point; refusing publication is a kernel configuration
    // failure, not a silent fallback or an unindexed mapping.
    // The begin-time admission names the backing the fault classified. A
    // completion that honestly replaced backing — a private copy, zero fill,
    // decompression or swap-in — publishes storage that admission does not
    // cover, so it is withdrawn and the replacement is admitted now. A
    // completion that kept the classified backing reuses the begin-time
    // admission: if that backing's epoch closed during the I/O the handle is
    // already stale and publication will refuse it, which is the proof this
    // admission exists to provide.
    var admission = transactions[slot].admissionHandoff
    var companionAdmission = transactions[slot].companionAdmissionHandoff
    if finalIdentity != old.identity {
      if let existing = admission { _ = handoffs.withdrawAdmission(existing) }
      if let existing = companionAdmission { _ = handoffs.withdrawAdmission(existing) }
      transactions[slot].admissionHandoff = nil
      transactions[slot].companionAdmissionHandoff = nil
      admission = nil
      companionAdmission = nil
    }
    if admission == nil {
      guard let opened = handoffs.openForPublication(
        finalBacking.identity, kind: finalBacking.kind, lease: finalBacking.lease)
      else {
        let failure = handoffAdmissionFailure(finalBacking.identity)
        releaseTransaction(slot)
        return VirtBackingAdvance(step: .terminal(failure), handoff: handoff)
      }
      admission = opened
      transactions[slot].admissionHandoff = admission
      if sharedTableCompanion(of: request.consumer) != nil {
        guard let companionOpened = handoffs.openForPublication(
          finalBacking.identity, kind: finalBacking.kind, lease: finalBacking.lease)
        else {
          let failure = handoffAdmissionFailure(finalBacking.identity)
          releaseTransaction(slot)
          return VirtBackingAdvance(step: .terminal(failure), handoff: handoff)
        }
        companionAdmission = companionOpened
        transactions[slot].companionAdmissionHandoff = companionAdmission
      }
    }
    let publication = transactions[slot].publication
    let write = publication.permission == .writable
    let execute = publication.permission == .executable
    var reservation: VirtShareHandle? = nil
    if shares.lookup(
      finalBacking.identity, consumer: request.consumer, virtualAddress: request.pageBase) == nil
    {
      guard shares.canInsert(
        finalBacking.identity, consumer: request.consumer, virtualAddress: request.pageBase),
        let reserved = shares.reservePublication(
          finalBacking.identity, consumer: request.consumer,
          virtualAddress: request.pageBase, write: write, execute: execute)
      else {
        releaseTransaction(slot)
        return VirtBackingAdvance(step: .terminal(.configurationExhausted), handoff: handoff)
      }
      reservation = reserved
    }
    var companionReservation: VirtShareHandle? = nil
    if let companion = sharedTableCompanion(of: request.consumer),
      shares.lookup(
        finalBacking.identity, consumer: companion, virtualAddress: request.pageBase) == nil
    {
      guard shares.canInsert(
        finalBacking.identity, consumer: companion, virtualAddress: request.pageBase),
        let reservedCompanion = shares.reservePublication(
          finalBacking.identity, consumer: companion,
          virtualAddress: request.pageBase, write: write, execute: execute)
      else {
        if let reservation { _ = shares.cancelPublicationReservation(reservation) }
        releaseTransaction(slot)
        return VirtBackingAdvance(step: .terminal(.configurationExhausted), handoff: handoff)
      }
      companionReservation = reservedCompanion
    }
    transactions[slot].backing = finalBacking
    transactions[slot].reservedShare = reservation
    transactions[slot].reservedCompanionShare = companionReservation
    transactions[slot].admissionHandoff = admission
    transactions[slot].companionAdmissionHandoff = companionAdmission
    transactions[slot].state = .awaitingPublication
    return VirtBackingAdvance(
      step: .publish(finalBacking.identity, transactions[slot].publication), handoff: handoff)
  }

  private func handoffAdmissionFailure(_ identity: VirtBackingIdentity) -> VirtFaultTerminal {
    if handoffs.snapshot(of: identity) == nil { return .configurationExhausted }
    return .retry
  }

  private enum VirtPublicationLinkResult {
    case linkedNewConsumer
    case linkedExistingConsumer
    case retry
    case tablesRefused
  }

  /// Link one exactly proved publication relation. The operation is shared
  /// by the faulting consumer and the CPU companion of an SVA device
  /// publication; both consume the same backing and therefore use identical
  /// authority bits, but their lifetimes and invalidation mechanisms remain
  /// separate relations as MM-238 requires.
  private func linkPublication(
    backing: VirtBackingSnapshot,
    consumer: VirtConsumer,
    pageBase: UInt64,
    write: Bool,
    execute: Bool,
    reservation: VirtShareHandle?,
    admission: VirtHandoffHandle?
  ) -> VirtPublicationLinkResult {
    func cancelReservation() {
      if let reservation { _ = shares.cancelPublicationReservation(reservation) }
    }
    let existing = shares.lookup(
      backing.identity, consumer: consumer, virtualAddress: pageBase)
    guard let handoffHandle = admission else {
      cancelReservation()
      return .tablesRefused
    }

    if let existing {
      // Repeat publication is idempotent, but read-to-write and
      // read-to-execute upgrades move exactly their scoped authority counts.
      if write && !existing.writePublished {
        guard !existing.executePublished,
          shares.setPermissions(existing.handle, write: true, execute: execute)
        else {
          cancelReservation()
          return .tablesRefused
        }
        guard handoffs.markWritePublished(handoffHandle) else {
          _ = shares.setPermissions(
            existing.handle, write: existing.writePublished, execute: existing.executePublished)
          cancelReservation()
          return .tablesRefused
        }
      } else if execute != existing.executePublished {
        guard execute, !existing.executePublished,
          shares.setPermissions(existing.handle, write: existing.writePublished, execute: true)
        else {
          cancelReservation()
          return .tablesRefused
        }
        guard handoffs.markExecutePublished(handoffHandle) else {
          _ = shares.setPermissions(
            existing.handle, write: existing.writePublished, execute: existing.executePublished)
          cancelReservation()
          return .tablesRefused
        }
      }
      cancelReservation()
      return .linkedExistingConsumer
    }

    guard let reservation else { return .tablesRefused }
    guard handoffs.publish(handoffHandle, write: write, execute: execute) else {
      _ = shares.cancelPublicationReservation(reservation)
      return .retry
    }
    guard shares.commitPublication(reservation) else {
      _ = handoffs.unpublish(handoffHandle, write: write, execute: execute)
      _ = shares.cancelPublicationReservation(reservation)
      return .tablesRefused
    }
    return .linkedNewConsumer
  }

  /// Finish after the translation owner reports publication. Reverse-index
  /// capacity was reserved before the translation owner received the publish
  /// step, so success links the already-reserved relation and admits exactly
  /// one backing consumer in one serialized finish. A failed publication
  /// cancels only the reservation; it never removes another live relation.
  /// `pageBase` and `publishedConsumer` are the translation owner's proof of
  /// exactly which translation went live: the reverse index is the revocation
  /// authority for copy-on-write and backing handoff, so a publication that
  /// does not name the faulting page and consumer can never be indexed —
  /// indexing it would let revocation invalidate one translation while
  /// counting another.
  /// `permission` is the proof of exactly which access bits the translation
  /// owner wrote. It must be the step's permission: a translation published
  /// with more authority than the step granted would escape the revocation
  /// class that authority belongs to — a writable translation the index
  /// counts as read-only survives copy-on-write revocation while still
  /// writing the shared frame.
  public borrowing func finishPublication(
    _ handle: VirtFaultTransactionHandle, published: Bool,
    pageBase: UInt64, consumer publishedConsumer: VirtConsumer,
    permission publishedPermission: VirtPublicationPermission
  ) -> VirtFaultStep {
    guard valid(handle), transactions[handle.slot].state == .awaitingPublication else {
      return .terminal(.tablesRefused)
    }
    let slot = handle.slot
    let request = transactions[slot].request
    let backing = transactions[slot].backing
    let publication = transactions[slot].publication
    let reservation = transactions[slot].reservedShare
    let companionReservation = transactions[slot].reservedCompanionShare
    if !published {
      if let reservation { _ = shares.cancelPublicationReservation(reservation) }
      if let companionReservation { _ = shares.cancelPublicationReservation(companionReservation) }
      releaseTransaction(slot)
      return .terminal(.retry)
    }
    guard publishedConsumer == request.consumer, pageBase == request.pageBase,
      publishedPermission == publication.permission
    else {
      if let reservation { _ = shares.cancelPublicationReservation(reservation) }
      if let companionReservation { _ = shares.cancelPublicationReservation(companionReservation) }
      releaseTransaction(slot)
      return .terminal(.tablesRefused)
    }

    let write = publication.permission == .writable
    let execute = publication.permission == .executable
    let primary = linkPublication(
      backing: backing, consumer: request.consumer, pageBase: request.pageBase,
      write: write, execute: execute,
      reservation: reservation, admission: transactions[slot].admissionHandoff)
    switch primary {
    case .linkedNewConsumer:
      transactions[slot].admissionHandoff = nil
    case .linkedExistingConsumer:
      break
    case .retry:
      if let companionReservation { _ = shares.cancelPublicationReservation(companionReservation) }
      releaseTransaction(slot)
      return .terminal(.retry)
    case .tablesRefused:
      if let companionReservation { _ = shares.cancelPublicationReservation(companionReservation) }
      releaseTransaction(slot)
      return .terminal(.tablesRefused)
    }

    if let companion = sharedTableCompanion(of: request.consumer) {
      let linkedCompanion = linkPublication(
        backing: backing, consumer: companion, pageBase: request.pageBase,
        write: write, execute: execute,
        reservation: companionReservation,
        admission: transactions[slot].companionAdmissionHandoff)
      switch linkedCompanion {
      case .linkedNewConsumer:
        transactions[slot].companionAdmissionHandoff = nil
      case .linkedExistingConsumer:
        break
      case .retry, .tablesRefused:
        // Correct serialized integration cannot reach this after capacity
        // was reserved and the joint publication proof was accepted. If a
        // malformed integration does, the transaction still fails closed
        // rather than silently pretending the companion's independent CPU
        // lifetime is the device relation.
        releaseTransaction(slot)
        return .terminal(.tablesRefused)
      }
    }

    releaseTransaction(slot)
    return .completed
  }

  /// Cancel every in-flight fault of one consumer that has not already entered
  /// its publication critical section. An operation not yet marked started is
  /// withdrawn entirely (its handoff transfer is cancelled); one already
  /// started finishes its backing handoff but never publishes. The
  /// caller uses this during address-space or device-binding teardown before
  /// dropping the consumer's live translations with `dropConsumer`.
  public borrowing func cancelFaults(consumer: VirtConsumer) -> Int {
    guard let bucket = consumerBucket(consumer) else {
      transactionState.pointee.lastCancellationProbeCount = 0
      return 0
    }
    var count = 0
    var probes = 0
    var slot = transactions[bucket].consumerBucketHead
    var seen = 0
    while slot >= 0, seen < transactions.count {
      seen += 1
      probes += 1
      let current = slot
      // Releasing an unstarted transaction unlinks it. Capture the chain's
      // next link first so one exact-chain pass still reaches every later
      // in-flight fault of this consumer.
      let next = transactions[current].consumerNext
      if transactions[current].active, transactions[current].consumerLinked,
        transactions[current].request.consumer == consumer,
        transactions[current].state != .awaitingPublication
      {
        if transactions[current].state == .awaitingBacking && !transactions[current].backingStarted {
          if let mutation = transactions[current].mutation {
            _ = handoffs.cancelTransfer(transactions[current].backing.identity, mutation: mutation)
          }
          count += 1
          releaseTransaction(current)
        } else {
          if !transactions[current].cancelRequested { count += 1 }
          transactions[current].cancelRequested = true
        }
      }
      slot = next
    }
    transactionState.pointee.lastCancellationProbeCount = probes
    return count
  }

  /// Number of consumer-chain nodes inspected by the most recent
  /// `cancelFaults`. Diagnostic scale evidence for teardown: the walk is the
  /// target consumer's fixed hash chain, never a scan of unrelated in-flight
  /// fault history.
  public borrowing func cancellationProbeCount() -> Int {
    transactionState.pointee.lastCancellationProbeCount
  }

  /// Enumerate the exact translations of one revocation scope. Device and CPU
  /// consumers are both present; their invalidation mechanisms differ, but
  /// their backing ownership rule does not. Memory-owner revocation uses the
  /// bounded batch executor; this whole-chain form remains for diagnostics and
  /// callers that have already bounded the fan-out themselves.
  public borrowing func forEachRevocationTarget(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope,
    _ visit: (VirtShareEntry) -> Void
  ) -> Int {
    shares.forEachRevocationTarget(identity, scope: scope, visit)
  }

  /// Record one translation invalidation completed outside the fault machine.
  /// The share relation is removed first, then exactly one backing consumer
  /// is unpublished. Both happen in this one serialized call so a crash or
  /// refusal cannot leave them counting different consumers.
  public borrowing func completeRevokedTranslation(
    _ share: VirtShareHandle
  ) -> VirtTransferStatus? {
    guard let removed = shares.remove(share) else { return nil }
    guard handoffs.unpublishOne(
      removed.identity, write: removed.writePublished, execute: removed.executePublished)
    else { return nil }
    guard let snapshot = handoffs.snapshot(of: removed.identity) else { return .ready }
    if snapshot.state == .readyForMutation { return .ready }
    if snapshot.state == .transferRequested {
      // The drain count is scoped exactly like the ledger's own readiness:
      // an authority-only mutation is not entitled to wait for consumers
      // whose access it does not withdraw, and a storage mutation is not
      // done while any consumer remains.
      let scope = snapshot.mutation.map(virtBackingMutationRevocationScope) ?? .allConsumers
      let remaining = virtRevocationConsumerCount(snapshot, scope: scope)
      return remaining == 0 ? .ready : .revokeRequired(remaining)
    }
    return .ready
  }

  /// Forget one translation removed by unmap, protect or process teardown.
  /// Unlike `completeRevokedTranslation` this is not tied to a backing
  /// transfer, but the consumer-count ordering is the same.
  public borrowing func forgetTranslation(_ share: VirtShareHandle) -> Bool {
    guard let removed = shares.remove(share) else { return false }
    return handoffs.unpublishOne(
      removed.identity, write: removed.writePublished, execute: removed.executePublished)
  }

  /// Drop every indexed translation of a consumer after the caller has
  /// invalidated the whole CPU context or device PASID. Returns the number of
  /// backing consumers removed. The work is one pass over exactly that
  /// consumer's chain, never unrelated mappings and never a repeated head
  /// scan that multiplies collision fan-out by the number of translations
  /// being dropped.
  public borrowing func dropConsumer(_ consumer: VirtConsumer) -> Int {
    var count = 0
    _ = shares.removeAll(
      consumer: consumer, virtualBase: 0, virtualSize: UInt64.max,
      scope: .allConsumers
    ) { removed in
      if handoffs.unpublishOne(
        removed.identity, write: removed.writePublished, execute: removed.executePublished)
      {
        count += 1
      }
    }
    return count
  }

  /// Consumer-chain nodes inspected by the most recent scoped teardown.
  /// Diagnostic scale evidence for `dropConsumer` and `dropRange`: wholesale
  /// removal is one exact-chain pass, not backing history or repeated scans
  /// of collisions already proved foreign to the consumer being dropped.
  public borrowing func consumerTeardownProbeCount() -> Int {
    shares.consumerRemovalProbeCount()
  }

  /// Withdraw write or execute authority from the indexed translations of one
  /// consumer inside one virtual page-base interval, after the translation
  /// owner has already edited exactly that span's table entries in place.
  /// Unlike `dropRange`, the relations remain indexed because the consumer
  /// still holds read authority and therefore still occupies backing storage;
  /// only the scoped authority counts move. Each share-index bit change and
  /// its handoff-ledger count change happen in the same serialized scan, so a
  /// waiting protection transfer can become ready exactly when its final
  /// consumer of that authority is withdrawn. `handoffRefusals` is evidence
  /// that the two coordination indexes were already inconsistent (normally
  /// because a relation was inserted without a backing-consumer admission);
  /// correct serialized composition cannot produce it.
  public borrowing func revokeRangePermissions(
    consumer: VirtConsumer, virtualBase: UInt64, virtualSize: UInt64,
    scope: VirtRevocationScope
  ) -> VirtProtectionRevocationReport {
    var report = VirtProtectionRevocationReport()
    let relations = shares.revokePermissionsAll(
      consumer: consumer, virtualBase: virtualBase, virtualSize: virtualSize, scope: scope
    ) { entry, writeRevoked, executeRevoked in
      if writeRevoked { report.writeRevoked += 1 }
      if executeRevoked { report.executeRevoked += 1 }
      let counted = handoffs.revokePublishedAuthorityOne(
        entry.identity, write: writeRevoked, execute: executeRevoked)
      if !counted { report.handoffRefusals += 1 }
      return counted
    }
    report.relations = relations
    return report
  }

  /// Drop the indexed translations of one consumer inside one virtual
  /// page-base interval after the caller has invalidated exactly that span.
  /// This is the unmap and protect-range teardown composition: each removed
  /// relation unpublishes exactly its backing consumer count in the same
  /// serialized operation, so a backing transfer waiting on a revocation of
  /// this range observes the drain exactly. `scope` is `.allConsumers` for an
  /// unmap; a protect downgrade that invalidates rather than editing in place
  /// passes the mutation's revocation scope so read authority it does not
  /// withdraw is never dropped.
  public borrowing func dropRange(
    consumer: VirtConsumer, virtualBase: UInt64, virtualSize: UInt64,
    scope: VirtRevocationScope = .allConsumers
  ) -> Int {
    shares.removeAll(
      consumer: consumer, virtualBase: virtualBase, virtualSize: virtualSize, scope: scope
    ) { removed in
      _ = handoffs.unpublishOne(
        removed.identity, write: removed.writePublished, execute: removed.executePublished)
    }
  }

  /// Start a backing mutation outside the fault path: compression, swap-out,
  /// purge, decommit or destruction. The returned status names how many
  /// relevant consumers still have to pass through `completeRevokedTranslation`.
  public borrowing func beginBackingTransfer(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?,
    mutation: VirtBackingMutation
  ) -> VirtTransferStatus {
    handoffs.requestTransfer(identity, kind: kind, lease: lease, mutation: mutation)
  }

  public borrowing func cancelBackingTransfer(
    _ identity: VirtBackingIdentity, mutation: VirtBackingMutation
  ) -> Bool {
    handoffs.cancelTransfer(identity, mutation: mutation)
  }

  /// Complete an out-of-fault mutation after its object backing has been
  /// replaced or removed. The returned handoff is the first point at which
  /// its lease may be unpinned or its frame reused.
  public borrowing func completeBackingTransfer(
    _ identity: VirtBackingIdentity, mutation: VirtBackingMutation
  ) -> VirtBackingRelease? {
    handoffs.completeTransfer(identity, mutation: mutation)
  }

  /// Close backing that was never published and is going away with its
  /// object. Nonnil is proof that no translation consumer existed.
  public borrowing func closeUnpublishedBacking(
    _ identity: VirtBackingIdentity
  ) -> VirtBackingRelease? {
    handoffs.closeIfUnpublished(identity)
  }

  public borrowing func activeTransactions() -> Int {
    transactionState.pointee.activeCount
  }
}
