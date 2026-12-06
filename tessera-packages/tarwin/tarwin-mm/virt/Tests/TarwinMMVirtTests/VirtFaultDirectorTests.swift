import TarwinMMVirt
import XCTest

final class VirtFaultDirectorTests: XCTestCase {
  private let backingID = VirtBackingIdentity(object: 71, page: 2, backing: 71002)
  private let consumer = VirtConsumer.cpu(addressSpace: 9)

  private func withDirector(
    shareCapacity: Int = 8, handoffCapacity: Int = 8, transactionCapacity: Int = 4,
    _ body: (borrowing VirtFaultDirector) -> Void
  ) {
    var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: shareCapacity)
    var shareState = VirtShareIndexState()
    var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: handoffCapacity)
    var handoffState = VirtHandoffIndexState()
    var transactions = [VirtFaultTransactionRecord](
      repeating: VirtFaultTransactionRecord(), count: transactionCapacity)
    var transactionState = VirtFaultTransactionIndexState()
    shareRecords.withUnsafeMutableBufferPointer { shareBuffer in
      handoffRecords.withUnsafeMutableBufferPointer { handoffBuffer in
        transactions.withUnsafeMutableBufferPointer { transactionBuffer in
          let shares = VirtShareIndex(records: shareBuffer, state: &shareState)
          let handoffs = VirtHandoffLedger(records: handoffBuffer, state: &handoffState)
          let director = VirtFaultDirector(
            transactions: transactionBuffer, transactionState: &transactionState,
            shares: shares, handoffs: handoffs)
          body(director)
        }
      }
    }
  }

  private func request(
    access: VirtFaultAccess, address: UInt64 = 0x1000,
    consumer: VirtConsumer? = nil
  ) -> VirtFaultRequest {
    VirtFaultRequest(
      consumer: consumer ?? self.consumer, address: address, access: access, origin: .user,
      cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64)
  }

  private func mapping(
    kind: VirtBackingKind, exclusive: Bool = false, lease: VirtPagerLease? = nil,
    tagged: Bool = false
  ) -> VirtMappingLookup {
    .mapping(
      VirtMappingSnapshot(
        base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
        backing: VirtBackingSnapshot(
          identity: backingID, kind: kind, exclusive: exclusive, lease: lease,
          tagged: tagged), mappingEpoch: 1))
  }

  private func admit(
    _ director: borrowing VirtFaultDirector, kind: VirtBackingKind,
    lease: VirtPagerLease? = nil, consumer: VirtConsumer? = nil,
    virtualAddress: UInt64, write: Bool
  ) -> VirtShareHandle {
    let admitted = consumer ?? self.consumer
    guard let handoff = director.handoffs.openForPublication(
      backingID, kind: kind, lease: lease),
      director.handoffs.publish(handoff, write: write),
      let share = director.shares.insert(
        backingID, consumer: admitted, virtualAddress: virtualAddress,
        write: write, execute: false)
    else {
      fatalError("failed to admit translation")
    }
    return share
  }


  private func codeMapping() -> VirtMappingLookup {
    .mapping(
      VirtMappingSnapshot(
        base: 0x1000, size: 4096, readable: true, writable: false, executable: true,
        backing: VirtBackingSnapshot(
          identity: backingID, kind: .code, exclusive: false), mappingEpoch: 1))
  }

  private func admitExecute(
    _ director: borrowing VirtFaultDirector, kind: VirtBackingKind = .code,
    consumer: VirtConsumer? = nil, virtualAddress: UInt64
  ) -> VirtShareHandle {
    let admitted = consumer ?? self.consumer
    guard let handoff = director.handoffs.openForPublication(backingID, kind: kind, lease: nil),
      director.handoffs.publish(handoff, write: false, execute: true),
      let share = director.shares.insert(
        backingID, consumer: admitted, virtualAddress: virtualAddress,
        write: false, execute: true)
    else {
      fatalError("failed to admit execute translation")
    }
    return share
  }

  /// Find CPU consumers landing in the test consumer's fixed hash bucket at
  /// the given share-table capacity. The search uses the index's observable
  /// chain length rather than duplicating its hash function.
  private func collidingCPUConsumers(capacity: Int, count: Int) -> [VirtConsumer] {
    var records = [VirtShareRecord](repeating: VirtShareRecord(), count: capacity)
    var state = VirtShareIndexState()
    var found: [VirtConsumer] = []
    records.withUnsafeMutableBufferPointer { buffer in
      let index = VirtShareIndex(records: buffer, state: &state)
      guard index.insert(
        backingID, consumer: consumer, virtualAddress: 0x1000,
        write: false, execute: false) != nil
      else { return }
      var serial: UInt64 = 10
      var virtualAddress: UInt64 = 0x2000
      while found.count < count && serial < 100_000 {
        if serial != consumer.addressSpace {
          let candidate = VirtConsumer.cpu(addressSpace: serial)
          let before = index.consumerChainProbeCount(consumer)
          if let handle = index.insert(
            backingID, consumer: candidate, virtualAddress: virtualAddress,
            write: false, execute: false)
          {
            if index.consumerChainProbeCount(consumer) == before + 1 {
              found.append(candidate)
            } else {
              _ = index.remove(handle)
            }
          }
        }
        serial += 1
        virtualAddress += 0x1000
      }
    }
    return found
  }

  /// Section 13.12 device publication writes the process page table as well
  /// as answering the device. Those are two independent reverse-index
  /// relations even though one joint publication operation creates them:
  /// PASID teardown may remove the device's grant, but it is not evidence
  /// that the processor's own table entry or cached translation is gone.
  func testDevicePublicationIndexesTheSharedTableCpuCompanionSeparately() {
    withDirector { director in
      let device = VirtConsumer.devicePageRequest(device: 4, pasid: 8, addressSpace: 9)
      let request = VirtFaultRequest(
        consumer: device, address: 0x1000, access: .write, origin: .device,
        cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64,
        deviceBinding: VirtDeviceBindingSnapshot(consumer: device, pageTableEpoch: 11))
      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request, lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident device write must reach backing resolution") }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .publish(backingID, _) = advanced.step else {
        return XCTFail("resident device write must publish")
      }
      XCTAssertEqual(
        director.finishPublication(
          transaction, published: true, pageBase: 0x1000, consumer: device,
          permission: .writable),
        .completed)

      XCTAssertNotNil(director.shares.lookup(backingID, consumer: device, virtualAddress: 0x1000))
      XCTAssertNotNil(
        director.shares.lookup(
          backingID, consumer: .cpu(addressSpace: 9), virtualAddress: 0x1000))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 2)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 2)

      XCTAssertEqual(director.dropConsumer(device), 1)
      XCTAssertNil(director.shares.lookup(backingID, consumer: device, virtualAddress: 0x1000))
      XCTAssertNotNil(
        director.shares.lookup(
          backingID, consumer: .cpu(addressSpace: 9), virtualAddress: 0x1000))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 1)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 1)
    }
  }

  func testCopyOnWriteFaultRevokesEveryConsumerBeforeCopyAndPublishesPrivateFrame() {
    withDirector { director in
      let device = VirtConsumer.deviceTranslatedAccess(device: 3, pasid: 7, addressSpace: 9)
      let cpuShare = admit(
        director, kind: .copyOnWrite, virtualAddress: 0x3000, write: true)
      let deviceShare = admit(
        director, kind: .copyOnWrite, consumer: device, virtualAddress: 0x5000, write: false)

      let started = director.begin(request(access: .write), lookup: mapping(kind: .copyOnWrite))
      guard case .transaction(let transaction, .revokeTranslations(let identity, .allConsumers)) = started
      else { return XCTFail("copy-on-write write must start with total revocation") }
      XCTAssertEqual(identity, backingID)
      var targets: [VirtShareEntry] = []
      XCTAssertEqual(
        director.forEachRevocationTarget(backingID, scope: .allConsumers) { targets.append($0) }, 2)
      XCTAssertEqual(Set(targets.map(\.handle.slot)), Set([cpuShare.slot, deviceShare.slot]))

      XCTAssertEqual(director.completeRevokedTranslation(cpuShare), .revokeRequired(1))
      XCTAssertEqual(director.completeRevokedTranslation(deviceShare), .ready)
      guard case .restoreBacking(.copyOnWrite, backingID) = director.finishRevocation(
        transaction, complete: true)
      else { return XCTFail("drained revocation must admit the private copy") }

      let copiedID = VirtBackingIdentity(object: 71, page: 2, backing: 81002)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(copiedID, tags: false), mappingEpoch: 1)
      XCTAssertEqual(advanced.handoff?.identity, backingID)
      guard case .publish(copiedID, let publication) = advanced.step else {
        return XCTFail("successful copy must publish the replacement backing")
      }
      XCTAssertEqual(publication.permission, .writable)
      XCTAssertEqual(director.finishPublication(transaction, published: true, pageBase: 0x1000, consumer: consumer, permission: .writable), .completed)
      XCTAssertEqual(director.activeTransactions(), 0)

      let published = director.shares.lookup(
        copiedID, consumer: consumer, virtualAddress: 0x1000)
      XCTAssertEqual(published?.writePublished, true)
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
      XCTAssertEqual(director.handoffs.snapshot(of: copiedID)?.consumers, 1)
      XCTAssertEqual(director.handoffs.snapshot(of: copiedID)?.writeConsumers, 1)
    }
  }

  func testSharedFileWriteUpgradeRevokesWritableConsumersButKeepsReaders() {
    let lease = VirtPagerLease(token: 44, physical: 0x6000)
    let writableBeforeDowngrade = VirtPagerLease(token: 44, physical: 0x6000, write: true)
    withDirector { director in
      _ = admit(
        director, kind: .fileShared, lease: writableBeforeDowngrade,
        virtualAddress: 0x3000, write: false)
      let writer = admit(
        director, kind: .fileShared, lease: writableBeforeDowngrade,
        virtualAddress: 0x5000, write: true)

      let started = director.begin(
        request(access: .write), lookup: mapping(kind: .fileShared, lease: lease))
      guard case .transaction(let transaction, .revokeTranslations(_, .writableConsumers)) = started
      else { return XCTFail("shared file write must upgrade through writable-only revocation") }
      var targets: [VirtShareEntry] = []
      XCTAssertEqual(
        director.forEachRevocationTarget(backingID, scope: .writableConsumers) { targets.append($0) }, 1)
      XCTAssertEqual(targets.first?.handle, writer)
      XCTAssertEqual(director.completeRevokedTranslation(writer), .ready)

      guard case .restoreBacking(.pagerWriteUpgrade, backingID) = director.finishRevocation(
        transaction, complete: true)
      else { return XCTFail("writable revocation must admit the lease upgrade") }
      let writableLease = VirtPagerLease(token: 44, physical: 0x6000, write: true)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithLease(backingID, writableLease, tags: false), mappingEpoch: 1)
      XCTAssertNil(advanced.handoff?.lease)
      XCTAssertEqual(director.finishPublication(transaction, published: true, pageBase: 0x1000, consumer: consumer, permission: .writable), .completed)

      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 2)
      XCTAssertEqual(snapshot?.writeConsumers, 1)
      XCTAssertEqual(snapshot?.lease?.write, true)
      XCTAssertEqual(snapshot?.lease?.dirty, true)
      var survivors = 0
      _ = director.shares.forEachBacking(backingID) { _ in survivors += 1 }
      XCTAssertEqual(survivors, 2)
    }
  }

  func testRevocationFailureReopensBackingAdmissionInsteadOfStrandingIt() {
    withDirector { director in
      _ = admit(director, kind: .copyOnWrite, virtualAddress: 0x3000, write: false)
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .write), lookup: mapping(kind: .copyOnWrite))
      else { return XCTFail("expected transaction") }
      guard case .terminal(.tablesRefused) = director.finishRevocation(
        transaction, complete: false)
      else { return XCTFail("failed revocation must be terminal") }
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.state, .open)
      XCTAssertNil(snapshot?.mutation)
    }
  }

  func testPublicationCapacityIsProvedBeforeATranslationMayBecomeLive() {
    withDirector(shareCapacity: 1) { director in
      let other = VirtBackingIdentity(object: 72, page: 0, backing: 72000)
      guard let otherHandoff = director.handoffs.openForPublication(
        other, kind: .resident, lease: nil),
        director.handoffs.publish(otherHandoff, write: false),
        director.shares.insert(
          other, consumer: consumer, virtualAddress: 0x8000, write: false, execute: false) != nil
      else { return XCTFail("failed to fill fixed share storage") }

      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident read must go directly to backing") }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .terminal(.configurationExhausted) = advanced.step else {
        return XCTFail("an unrepresentable translation must not reach publication")
      }
      XCTAssertNil(
        director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
    }
  }

  func testCopyCompletionMayNotClaimTheOldSharedBackingAsThePrivateCopy() {
    withDirector { director in
      let other = VirtConsumer.cpu(addressSpace: 10)
      let share = admit(
        director, kind: .copyOnWrite, consumer: other, virtualAddress: 0x5000, write: false)
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .write), lookup: mapping(kind: .copyOnWrite))
      else { return XCTFail("expected transaction") }
      XCTAssertEqual(director.completeRevokedTranslation(share), .ready)
      _ = director.finishRevocation(transaction, complete: true)

      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(backingID, tags: false), mappingEpoch: 1)
      guard case .terminal(.exception(let exception)) = advanced.step else {
        return XCTFail("the old shared backing is not evidence of a private copy")
      }
      XCTAssertEqual(exception.kind, .backingFailure)
      XCTAssertNil(advanced.handoff)
      // The dishonest copy never mutated backing, revocation already took the
      // epoch's one consumer, and cancellation withdraws the mutation: the
      // epoch is empty, so the ledger closes it exactly as the withdrawal
      // rule requires rather than stranding a record nothing can complete.
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
      XCTAssertEqual(director.activeTransactions(), 0)
      // Closing the empty epoch never poisons the backing key: a later fault
      // on the same backing opens fresh coordination state.
      guard case .transaction = director.begin(
        request(access: .write), lookup: mapping(kind: .copyOnWrite))
      else { return XCTFail("a closed empty epoch must reopen on the next fault") }
    }
  }

  func testStaleMappingEpochReleasesRealBackingWorkButNeverPublishesIt() {
    withDirector { director in
      let share = admit(director, kind: .copyOnWrite, virtualAddress: 0x3000, write: false)
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .write), lookup: mapping(kind: .copyOnWrite))
      else { return XCTFail("expected transaction") }
      XCTAssertEqual(director.completeRevokedTranslation(share), .ready)
      _ = director.finishRevocation(transaction, complete: true)
      let copiedID = VirtBackingIdentity(object: 71, page: 2, backing: 83002)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(copiedID, tags: false), mappingEpoch: 2)
      XCTAssertEqual(advanced.step, .terminal(.retry))
      XCTAssertEqual(advanced.handoff?.identity, backingID)
      XCTAssertNil(director.shares.lookup(copiedID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertNil(director.handoffs.snapshot(of: copiedID))
      XCTAssertEqual(director.activeTransactions(), 0)
    }
  }

  func testCanceledFaultCompletesBackingHandoffButNeverPublishes() {
    withDirector { director in
      let share = admit(director, kind: .copyOnWrite, virtualAddress: 0x3000, write: false)
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .write), lookup: mapping(kind: .copyOnWrite))
      else { return XCTFail("expected transaction") }
      XCTAssertEqual(director.completeRevokedTranslation(share), .ready)
      _ = director.finishRevocation(transaction, complete: true)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      XCTAssertEqual(director.cancelFaults(consumer: consumer), 1)
      let copiedID = VirtBackingIdentity(object: 71, page: 2, backing: 84002)
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(copiedID, tags: false), mappingEpoch: 1)
      XCTAssertEqual(advanced.step, .terminal(.retry))
      XCTAssertEqual(advanced.handoff?.identity, backingID)
      XCTAssertNil(director.shares.lookup(copiedID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertEqual(director.activeTransactions(), 0)
      XCTAssertEqual(director.cancelFaults(consumer: consumer), 0)
    }
  }

  func testCancelBeforeBackingStartWithdrawsTheOperationCleanly() {
    withDirector { director in
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("expected transaction") }
      XCTAssertEqual(director.cancelFaults(consumer: consumer), 1)
      XCTAssertEqual(director.activeTransactions(), 0)
      XCTAssertFalse(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .terminal = advanced.step else {
        return XCTFail("a withdrawn operation must never publish")
      }
      XCTAssertNil(advanced.handoff)
    }
  }

  func testCompressedTaggedMemoryMustReturnWithItsTagsPreserved() {
    withDirector { director in
      guard case .transaction(let transaction, .restoreBacking(.decompress, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .compressed, tagged: true))
      else { return XCTFail("compressed tagged memory must decompress") }
      let restoredID = VirtBackingIdentity(object: 71, page: 2, backing: 82002)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let dropped = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(restoredID, tags: false), mappingEpoch: 1)
      guard case .terminal(.exception(let exception)) = dropped.step else {
        return XCTFail("dropping compressed memory tags is not a resolved fault")
      }
      XCTAssertEqual(exception.kind, .backingFailure)

      guard case .transaction(let second, _) = director.begin(
        request(access: .read), lookup: mapping(kind: .compressed, tagged: true))
      else { return XCTFail("second compressed fault expected") }
      XCTAssertTrue(director.backingOperationStarted(second))
      let preserved = director.finishBacking(
        second, completion: .resolvedWithoutLease(restoredID, tags: true), mappingEpoch: 1)
      guard case .publish(restoredID, _) = preserved.step else {
        return XCTFail("preserved tags must reach publication")
      }
    }
  }

  func testCompressedRestorationExcludesConcurrentStorageConsumersUntilCompletion() {
    withDirector { director in
      guard case .transaction(let transaction, .restoreBacking(.decompress, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .compressed))
      else { return XCTFail("compressed memory must decompress") }
      let inFlight = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(inFlight?.mutation, .decompressionRestore)
      XCTAssertEqual(inFlight?.state, .readyForMutation)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .compressed, lease: nil, mutation: .swapOut),
        .conflict)

      let competingReader = VirtConsumer.cpu(addressSpace: 10)
      XCTAssertEqual(
        director.begin(
          request(access: .read, consumer: competingReader), lookup: mapping(kind: .compressed)),
        .terminal(.retry))
      XCTAssertEqual(director.activeTransactions(), 1)

      let restoredID = VirtBackingIdentity(object: 71, page: 2, backing: 82003)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(restoredID, tags: false), mappingEpoch: 1)
      XCTAssertEqual(advanced.handoff?.identity, backingID)
      guard case .publish(restoredID, _) = advanced.step else {
        return XCTFail("completed decompression must publish resident replacement backing")
      }
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
    }
  }

  func testSwapInRestorationOwnsTheSwapGenerationWhileReadIsInFlight() {
    withDirector { director in
      guard case .transaction(_, .restoreBacking(.swapIn, backingID)) = director.begin(
        request(access: .write), lookup: mapping(kind: .swapped))
      else { return XCTFail("swapped memory must be restored") }
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.mutation, .swapInRestore)
      let competingReader = VirtConsumer.cpu(addressSpace: 10)
      XCTAssertEqual(
        director.begin(
          request(access: .read, consumer: competingReader), lookup: mapping(kind: .swapped)),
        .terminal(.retry))
    }
  }

  func testFailedRestorationReopensSourceBackingForAFreshFault() {
    withDirector { director in
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .read), lookup: mapping(kind: .compressed))
      else { return XCTFail("compressed memory must decompress") }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let failed = director.finishBacking(transaction, completion: .failed, mappingEpoch: 1)
      guard case .terminal(.exception(let exception)) = failed.step else {
        return XCTFail("failed decompression must be a backing failure")
      }
      XCTAssertEqual(exception.kind, .backingFailure)
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
      XCTAssertEqual(director.handoffs.activeCount(), 0)

      guard case .transaction(_, .restoreBacking(.decompress, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .compressed))
      else { return XCTFail("a failed restoration must not strand its source backing") }
    }
  }

  func testCancellingUnstartedRestorationReleasesItsBackingTransferStorage() {
    withDirector { director in
      guard case .transaction(_, .restoreBacking(.decompress, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .compressed))
      else { return XCTFail("compressed memory must decompress") }
      XCTAssertEqual(director.handoffs.activeCount(), 1)
      XCTAssertEqual(director.cancelFaults(consumer: consumer), 1)
      XCTAssertEqual(director.activeTransactions(), 0)
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
      XCTAssertEqual(director.handoffs.activeCount(), 0)
    }
  }

  func testFailedPublicationCancelsOnlyTheReservationAndAdmitsNoConsumer() {
    withDirector { director in
      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident read must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .publish(backingID, _) = advanced.step else {
        return XCTFail("backing success must reach publication")
      }
      XCTAssertEqual(director.finishPublication(transaction, published: false, pageBase: 0x1000, consumer: consumer, permission: .writable), .terminal(.retry))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      // The fault was the epoch's only admission and it never became a
      // consumer: withdrawing it closes the empty record rather than leaking
      // fixed coordination storage.
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
      XCTAssertEqual(director.activeTransactions(), 0)
    }
  }

  func testOutOfFaultCompressionHandoffReleasesLeaseOnlyAfterConsumersAreGone() {
    let lease = VirtPagerLease(token: 91, physical: 0x9000, write: true)
    withDirector { director in
      let share = admit(
        director, kind: .resident, lease: lease, virtualAddress: 0x3000, write: true)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .resident, lease: lease, mutation: .compression),
        .revokeRequired(1))
      XCTAssertNil(director.completeBackingTransfer(backingID, mutation: .compression))
      XCTAssertEqual(director.completeRevokedTranslation(share), .ready)
      let release = director.completeBackingTransfer(backingID, mutation: .compression)
      XCTAssertEqual(release?.identity, backingID)
      XCTAssertEqual(release?.lease?.token, 91)
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
    }
  }

  func testConsumerChainCostFollowsTheConsumerRatherThanBackingHistory() {
    withDirector(shareCapacity: 1024, handoffCapacity: 1024) { director in
      var consumers: [VirtConsumer] = []
      for index in 0..<384 {
        let consumer = VirtConsumer.cpu(addressSpace: UInt64(2000 + index))
        let identity = VirtBackingIdentity(
          object: UInt64(3000 + index), page: 0, backing: UInt64(700000 + index))
        guard let handoff = director.handoffs.openForPublication(
          identity, kind: .resident, lease: nil),
          director.handoffs.publish(handoff, write: false),
          director.shares.insert(
            identity, consumer: consumer, virtualAddress: 0x1000,
            write: false, execute: false) != nil
        else { return XCTFail("failed to build consumer scale fixture") }
        consumers.append(consumer)
      }
      guard let last = consumers.last else { return XCTFail("missing consumer fixture") }
      let probes = director.shares.consumerChainProbeCount(last)
      XCTAssertGreaterThan(probes, 0)
      XCTAssertLessThan(probes, consumers.count)
    }
  }

  func testCachePolicyChangeRevokesEveryConsumerButReopensTheSameBackingLease() {
    let lease = VirtPagerLease(token: 92, physical: 0x9100, write: true)
    let other = VirtConsumer.cpu(addressSpace: 10)
    withDirector { director in
      let writer = admit(
        director, kind: .resident, lease: lease, virtualAddress: 0x3000, write: true)
      let reader = admit(
        director, kind: .resident, lease: lease, consumer: other,
        virtualAddress: 0x5000, write: false)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .resident, lease: lease, mutation: .cachePolicyChange),
        .revokeRequired(2))
      XCTAssertEqual(director.completeRevokedTranslation(writer), .revokeRequired(1))
      XCTAssertEqual(director.completeRevokedTranslation(reader), .ready)
      let completion = director.completeBackingTransfer(backingID, mutation: .cachePolicyChange)
      XCTAssertNotNil(completion)
      XCTAssertNil(completion?.lease)
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.state, .open)
      XCTAssertEqual(snapshot?.lease?.token, 92)
      XCTAssertEqual(snapshot?.consumers, 0)
      XCTAssertNil(snapshot?.mutation)
    }
  }

  func testCloneAliasesOfOneBackingAreOneRevocationSetAcrossObjectPages() {
    withDirector { director in
      let parentPage = VirtBackingIdentity(object: 71, page: 2, backing: 99002)
      let clonePage = VirtBackingIdentity(object: 88, page: 0, backing: 99002)
      let device = VirtConsumer.devicePageRequest(device: 4, pasid: 8, addressSpace: 9)
      guard let handoff = director.handoffs.openForPublication(
        parentPage, kind: .copyOnWrite, lease: nil),
        director.handoffs.publish(handoff, write: false),
        director.shares.insert(
          parentPage, consumer: device, virtualAddress: 0x3000,
          write: false, execute: false) != nil,
        director.handoffs.openForPublication(
          clonePage, kind: .copyOnWrite, lease: nil) != nil
      else { return XCTFail("same backing must use one handoff epoch") }

      var targets: [VirtShareEntry] = []
      _ = director.shares.forEachBacking(clonePage) { targets.append($0) }
      XCTAssertEqual(targets.count, 1)
      XCTAssertEqual(director.shares.activeCount(), 1)
      XCTAssertEqual(director.handoffs.snapshot(of: clonePage)?.consumers, 1)
    }
  }

  func testShareLookupCostFollowsItsBucketRatherThanActiveMappingHistory() {
    withDirector(shareCapacity: 1024, handoffCapacity: 1024) { director in
      var inserted: [(VirtBackingIdentity, VirtShareHandle)] = []
      for index in 0..<768 {
        let identity = VirtBackingIdentity(object: UInt64(1000 + index), page: index, backing: UInt64(500000 + index))
        guard let handoff = director.handoffs.openForPublication(
          identity, kind: .resident, lease: nil),
          director.handoffs.publish(handoff, write: false),
          let share = director.shares.insert(
            identity, consumer: consumer, virtualAddress: UInt64(index + 1) * 4096,
            write: false, execute: false)
        else { return XCTFail("failed to build scale fixture") }
        inserted.append((identity, share))
      }
      guard let last = inserted.last else { return XCTFail("missing scale fixture") }
      let probes = director.shares.lookupProbeCount(
        last.0, consumer: consumer, virtualAddress: 768 * 4096)
      XCTAssertGreaterThan(probes, 0)
      XCTAssertLessThan(probes, inserted.count)
      XCTAssertNotNil(director.shares.entry(for: last.1))
    }
  }

  func testInFlightFaultLosingBackingEpochNeverPublishesHandedOffStorage() {
    withDirector { director in
      // A plain read fault on resident backing admits the backing epoch when
      // the fault begins, before its backing step may leave serialization.
      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident read must reach backing") }
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.admissions, 1)

      // While the fault is in flight the backing is compressed away. No
      // consumer was ever published, so the handoff completes and closes the
      // epoch underneath the fault.
      XCTAssertEqual(
        director.beginBackingTransfer(backingID, kind: .resident, lease: nil, mutation: .compression),
        .ready)
      XCTAssertNotNil(director.completeBackingTransfer(backingID, mutation: .compression))
      XCTAssertNil(director.handoffs.snapshot(of: backingID))

      // The fault's backing step finishes honestly, but publication must be
      // refused: the frame it classified has been handed off and may be
      // reused. The access retries rather than mapping handed-off storage.
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .publish(backingID, _) = advanced.step else {
        return XCTFail("backing success must still reach the publication offer")
      }
      XCTAssertEqual(director.finishPublication(transaction, published: true, pageBase: 0x1000, consumer: consumer, permission: .readOnly), .terminal(.retry))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertEqual(director.activeTransactions(), 0)

      // The retried fault opens a fresh epoch: frame reuse must never be
      // poisoned by the closed one.
      guard case .transaction(_, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("retried fault must classify afresh") }
    }
  }

  func testPublicationDuringUnrelatedTransferIsRefusedAndRetried() {
    withDirector { director in
      // A live consumer keeps the compression transfer in its revocation
      // phase while the straggler read fault is in flight.
      let stragglerShare = admit(director, kind: .resident, virtualAddress: 0x3000, write: false)
      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident))
      else { return XCTFail("read fault must reach backing") }
      XCTAssertEqual(
        director.beginBackingTransfer(backingID, kind: .resident, lease: nil, mutation: .compression),
        .revokeRequired(1))

      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .publish(backingID, _) = advanced.step else {
        return XCTFail("backing success must reach the publication offer")
      }
      XCTAssertEqual(director.finishPublication(transaction, published: true, pageBase: 0x1000, consumer: consumer, permission: .readOnly), .terminal(.retry))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))

      // The admission withdrawn with the straggler must not have disturbed
      // the live consumer or its transfer accounting.
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 1)
      XCTAssertEqual(director.completeRevokedTranslation(stragglerShare), .ready)
      XCTAssertNotNil(director.completeBackingTransfer(backingID, mutation: .compression))
    }
  }

  func testConcurrentFaultsShareOneEpochWithoutClosingEachOther() {
    withDirector { director in
      guard case .transaction(let first, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("first read must reach backing") }
      guard case .transaction(let second, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read, address: 0x2000, consumer: .cpu(addressSpace: 11)),
        lookup: .mapping(
          VirtMappingSnapshot(
            base: 0x2000, size: 4096, readable: true, writable: true, executable: false,
            backing: VirtBackingSnapshot(
              identity: backingID, kind: .resident, exclusive: true), mappingEpoch: 1)))
      else { return XCTFail("second read must reach backing") }
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.admissions, 2)

      XCTAssertTrue(director.backingOperationStarted(second))
      _ = director.finishBacking(second, completion: .resolvedUnchanged, mappingEpoch: 1)
      XCTAssertEqual(director.finishPublication(second, published: false, pageBase: 0x1000, consumer: consumer, permission: .readOnly), .terminal(.retry))
      // The first fault still holds the epoch open: the empty-check must not
      // close a record another in-flight fault is about to publish through.
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.admissions, 1)

      XCTAssertTrue(director.backingOperationStarted(first))
      let advanced = director.finishBacking(first, completion: .resolvedUnchanged, mappingEpoch: 1)
      guard case .publish(backingID, _) = advanced.step else {
        return XCTFail("backing success must reach publication")
      }
      XCTAssertEqual(director.finishPublication(first, published: true, pageBase: 0x1000, consumer: consumer, permission: .readOnly), .completed)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 1)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.admissions, 0)
    }
  }

  func testCancellationWithdrawsBeginAdmissionWithoutStrandingTheEpoch() {
    withDirector { director in
      guard case .transaction(_, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident read must reach backing") }
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.admissions, 1)
      XCTAssertEqual(director.cancelFaults(consumer: consumer), 1)
      XCTAssertEqual(director.activeTransactions(), 0)
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
    }
  }

  func testCancellationChainRemovesUnstartedFaultsAndStillMarksStartedOnes() {
    withDirector { director in
      guard case .transaction(let unstarted, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("unstarted read must reach backing") }
      guard case .transaction(let started, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("started read must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(started))

      // One exact consumer-chain pass must survive unlinking the unstarted
      // transaction: the already-started sibling is still found and only
      // marked, so its backing handoff completes without publication.
      XCTAssertEqual(director.cancelFaults(consumer: consumer), 2)
      XCTAssertEqual(director.activeTransactions(), 1)
      guard case .terminal = director.finishBacking(
        unstarted, completion: .resolvedUnchanged, mappingEpoch: 1).step
      else { return XCTFail("a withdrawn fault must not remain valid") }
      let advanced = director.finishBacking(
        started, completion: .resolvedUnchanged, mappingEpoch: 1)
      XCTAssertEqual(advanced.step, .terminal(.retry))
      XCTAssertEqual(director.activeTransactions(), 0)
    }
  }

  func testConsumerCancellationCostFollowsTheConsumerRatherThanFaultHistory() {
    withDirector(handoffCapacity: 384, transactionCapacity: 384) { director in
      func residentLookup(_ identity: VirtBackingIdentity) -> VirtMappingLookup {
        .mapping(
          VirtMappingSnapshot(
            base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
            backing: VirtBackingSnapshot(
              identity: identity, kind: .resident, exclusive: true), mappingEpoch: 1))
      }

      guard case .transaction(_, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: residentLookup(backingID))
      else { return XCTFail("target read must reach backing") }
      var unrelated: [VirtConsumer] = []
      for index in 0..<255 {
        let other = VirtConsumer.cpu(addressSpace: UInt64(2000 + index))
        let identity = VirtBackingIdentity(
          object: UInt64(4000 + index), page: 0, backing: UInt64(900000 + index))
        guard case .transaction(_, .restoreBacking(.none, identity)) = director.begin(
          request(access: .read, consumer: other), lookup: residentLookup(identity))
        else { return XCTFail("failed to build cancellation scale fixture") }
        unrelated.append(other)
      }
      XCTAssertEqual(director.activeTransactions(), 256)

      XCTAssertEqual(director.cancelFaults(consumer: consumer), 1)
      XCTAssertEqual(director.activeTransactions(), 255)
      let probes = director.cancellationProbeCount()
      XCTAssertGreaterThan(probes, 0)
      XCTAssertLessThan(probes, unrelated.count)
    }
  }

  func testExecuteUpgradeOfReadOnlyCodeRelationMovesTheExecuteCountExactly() {
    withDirector { director in
      // The read fault of a code page publishes read-only.
      guard case .transaction(let readFault, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: codeMapping())
      else { return XCTFail("code read must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(readFault))
      _ = director.finishBacking(readFault, completion: .resolvedUnchanged, mappingEpoch: 1)
      XCTAssertEqual(director.finishPublication(readFault, published: true, pageBase: 0x1000, consumer: consumer, permission: .readOnly), .completed)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.executeConsumers, 0)

      // Executing the same page re-faults because the published translation
      // lacked the execute bit. The upgrade must move the ledger's execute
      // count with the translation bits rather than adding a consumer or
      // leaving the count read-only while the translation executes.
      guard case .transaction(let executeFault, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .execute), lookup: codeMapping())
      else { return XCTFail("code execute must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(executeFault))
      _ = director.finishBacking(executeFault, completion: .resolvedUnchanged, mappingEpoch: 1)
      XCTAssertEqual(director.finishPublication(executeFault, published: true, pageBase: 0x1000, consumer: consumer, permission: .executable), .completed)

      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 1)
      XCTAssertEqual(snapshot?.executeConsumers, 1)
      XCTAssertEqual(
        director.shares.lookup(
          backingID, consumer: consumer, virtualAddress: 0x1000)?.executePublished,
        true)
    }
  }

  func testRepeatPublicationNeverDowngradesExecuteInPlace() {
    withDirector { director in
      _ = admitExecute(director, virtualAddress: 0x1000)
      // An executable translation never faults for read, so a read
      // publication finding this relation means the protection change that
      // withdrew execute authority skipped its revocation. Recounting the
      // relation as read-only would conceal that; the refusal is terminal.
      guard case .transaction(let readFault, _) = director.begin(
        request(access: .read), lookup: codeMapping())
      else { return XCTFail("code read must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(readFault))
      _ = director.finishBacking(readFault, completion: .resolvedUnchanged, mappingEpoch: 1)
      XCTAssertEqual(
        director.finishPublication(readFault, published: true, pageBase: 0x1000, consumer: consumer, permission: .readOnly), .terminal(.tablesRefused))
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 1)
      XCTAssertEqual(snapshot?.executeConsumers, 1)
      XCTAssertEqual(
        director.shares.lookup(
          backingID, consumer: consumer, virtualAddress: 0x1000)?.executePublished,
        true)
    }
  }

  func testProtectionToReadWriteRevokesExecuteConsumersButKeepsReaders() {
    withDirector { director in
      let executor = admitExecute(director, kind: .resident, virtualAddress: 0x1000)
      _ = admit(director, kind: .resident, virtualAddress: 0x2000, write: false)

      guard case .revokeRequired(1) = director.beginBackingTransfer(
        backingID, kind: .resident, lease: nil, mutation: .protectToReadWrite)
      else {
        return XCTFail("read-write protection withdraws exactly the execute consumers")
      }
      var targets: [VirtShareEntry] = []
      XCTAssertEqual(
        director.forEachRevocationTarget(
          backingID, scope: virtBackingMutationRevocationScope(.protectToReadWrite)
        ) { targets.append($0) }, 1)
      XCTAssertEqual(targets.first?.handle, executor)
      XCTAssertEqual(director.completeRevokedTranslation(executor), .ready)

      // Authority-only completion reopens the same epoch: the backing frame
      // and its surviving readers were never handed off.
      let release = director.completeBackingTransfer(backingID, mutation: .protectToReadWrite)
      XCTAssertNotNil(release)
      XCTAssertNil(release?.lease)
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.state, .open)
      XCTAssertEqual(snapshot?.consumers, 1)
      XCTAssertEqual(snapshot?.executeConsumers, 0)
    }
  }

  func testProtectionToReadRevokesWritableAndExecuteButNeverPureReaders() {
    withDirector { director in
      let writer = admit(director, kind: .resident, virtualAddress: 0x3000, write: true)
      let executor = admitExecute(director, kind: .resident, virtualAddress: 0x1000)
      let reader = admit(director, kind: .resident, virtualAddress: 0x2000, write: false)

      guard case .revokeRequired(2) = director.beginBackingTransfer(
        backingID, kind: .resident, lease: nil, mutation: .protectToRead)
      else {
        return XCTFail("read protection withdraws write and execute together, never readers")
      }
      XCTAssertEqual(director.completeRevokedTranslation(writer), .revokeRequired(1))
      XCTAssertEqual(director.completeRevokedTranslation(executor), .ready)

      let release = director.completeBackingTransfer(backingID, mutation: .protectToRead)
      XCTAssertNotNil(release)
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 1)
      XCTAssertEqual(snapshot?.writeConsumers, 0)
      XCTAssertEqual(snapshot?.executeConsumers, 0)
      XCTAssertNotNil(
        director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x2000))
      _ = reader
    }
  }

  func testProtectionToNoneWaitsForEveryConsumerIncludingReaders() {
    withDirector { director in
      let writer = admit(director, kind: .resident, virtualAddress: 0x3000, write: true)
      let reader = admit(director, kind: .resident, virtualAddress: 0x2000, write: false)

      guard case .revokeRequired(2) = director.beginBackingTransfer(
        backingID, kind: .resident, lease: nil, mutation: .protectToNone)
      else { return XCTFail("no access withdraws every translation authority") }
      XCTAssertEqual(director.completeRevokedTranslation(writer), .revokeRequired(1))
      XCTAssertEqual(director.completeRevokedTranslation(reader), .ready)
      XCTAssertNotNil(director.completeBackingTransfer(backingID, mutation: .protectToNone))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.state, .open)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 0)
    }
  }

  func testWriteAndExecuteNeverShareOneRelation() {
    withDirector { director in
      guard let handoff = director.handoffs.openForPublication(
        backingID, kind: .resident, lease: nil)
      else { return XCTFail("expected admission") }
      XCTAssertFalse(director.handoffs.publish(handoff, write: true, execute: true))
      _ = director.handoffs.withdrawAdmission(handoff)
      XCTAssertNil(
        director.shares.insert(
          backingID, consumer: consumer, virtualAddress: 0x1000, write: true, execute: true))
    }
  }

  func testPublicationProofNamingTheWrongPageIsNeverIndexed() {
    withDirector { director in
      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident read must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      _ = director.finishBacking(transaction, completion: .resolvedUnchanged, mappingEpoch: 1)

      // The translation owner answering for a page or consumer other than
      // the faulting one can never be indexed: revocation would invalidate
      // one translation while counting another.
      XCTAssertEqual(
        director.finishPublication(
          transaction, published: true, pageBase: 0x2000, consumer: consumer, permission: .readOnly),
        .terminal(.tablesRefused))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x2000))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers ?? 0, 0)
      XCTAssertEqual(director.activeTransactions(), 0)
    }
  }

  func testPublicationProofNamingTheWrongConsumerIsNeverIndexed() {
    withDirector { director in
      guard case .transaction(let transaction, .restoreBacking(.none, backingID)) = director.begin(
        request(access: .read), lookup: mapping(kind: .resident, exclusive: true))
      else { return XCTFail("resident read must reach backing") }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      _ = director.finishBacking(transaction, completion: .resolvedUnchanged, mappingEpoch: 1)
      XCTAssertEqual(
        director.finishPublication(
          transaction, published: true, pageBase: 0x1000, consumer: .cpu(addressSpace: 11), permission: .readOnly),
        .terminal(.tablesRefused))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertEqual(director.activeTransactions(), 0)
    }
  }

  func testDropRangeUnpublishesExactlyTheBackingConsumersInsideTheRange() {
    withDirector { director in
      _ = admit(director, kind: .resident, virtualAddress: 0x1000, write: true)
      _ = admit(director, kind: .resident, virtualAddress: 0x2000, write: false)
      _ = admit(director, kind: .resident, virtualAddress: 0x5000, write: true)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 3)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 2)

      // An unmap of the first two pages drops their consumer counts; the
      // writable relation outside the range and its count survive exactly.
      XCTAssertEqual(
        director.dropRange(consumer: consumer, virtualBase: 0x1000, virtualSize: 0x2000), 2)
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 1)
      XCTAssertEqual(snapshot?.writeConsumers, 1)
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x2000))
      XCTAssertNotNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x5000))
    }
  }

  func testDropRangeWithExecuteScopeKeepsWritersAndReaders() {
    withDirector { director in
      _ = admit(director, kind: .resident, virtualAddress: 0x1000, write: true)
      _ = admitExecute(director, kind: .resident, virtualAddress: 0x2000)
      _ = admit(director, kind: .resident, virtualAddress: 0x3000, write: false)

      // A protect-to-read-write that invalidates rather than editing in
      // place drops exactly execute authority; write and read relations of
      // the same range are not its revocation targets.
      XCTAssertEqual(
        director.dropRange(
          consumer: consumer, virtualBase: 0x1000, virtualSize: 0x3000, scope: .executeConsumers),
        1)
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 2)
      XCTAssertEqual(snapshot?.executeConsumers, 0)
      XCTAssertEqual(snapshot?.writeConsumers, 1)
      XCTAssertNotNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertNotNil(director.shares.lookup(backingID, consumer: consumer, virtualAddress: 0x3000))
    }
  }

  func testInPlaceWriteProtectionRevocationKeepsConsumerButDrainsWriteAuthority() {
    withDirector { director in
      _ = admit(director, kind: .resident, virtualAddress: 0x1000, write: true)
      _ = admit(director, kind: .resident, virtualAddress: 0x2000, write: false)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 2)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 1)

      // A protect-to-read transfer is allowed to edit tables in place rather
      // than invalidate the whole relation: read authority still occupies the
      // backing frame, but its write authority must stop counting against the
      // protection transfer in the same serialized operation.
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .resident, lease: nil, mutation: .protectToRead),
        .revokeRequired(1))
      let report = director.revokeRangePermissions(
        consumer: consumer, virtualBase: 0x1000, virtualSize: 0x1000,
        scope: .writableConsumers)
      XCTAssertEqual(report.relations, 1)
      XCTAssertEqual(report.writeRevoked, 1)
      XCTAssertEqual(report.executeRevoked, 0)
      XCTAssertEqual(report.handoffRefusals, 0)

      guard let downgraded = director.shares.lookup(
        backingID, consumer: consumer, virtualAddress: 0x1000)
      else { return XCTFail("in-place downgrade must keep the read relation indexed") }
      XCTAssertFalse(downgraded.writePublished)
      let snapshot = director.handoffs.snapshot(of: backingID)
      XCTAssertEqual(snapshot?.consumers, 2)
      XCTAssertEqual(snapshot?.writeConsumers, 0)
      XCTAssertEqual(snapshot?.state, .readyForMutation)

      XCTAssertNotNil(director.completeBackingTransfer(backingID, mutation: .protectToRead))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.state, .open)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 2)
    }
  }

  func testInPlaceExecuteProtectionRevocationIsExactByRangeAndConsumer() {
    withDirector { director in
      let otherConsumer = VirtConsumer.cpu(addressSpace: 10)
      _ = admitExecute(director, virtualAddress: 0x1000)
      _ = admitExecute(director, virtualAddress: 0x2000)
      _ = admitExecute(director, consumer: otherConsumer, virtualAddress: 0x1000)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 3)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.executeConsumers, 3)

      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .code, lease: nil, mutation: .protectToReadWrite),
        .revokeRequired(3))
      // Revoking only one page of only the target consumer is not enough:
      // execute consumers outside the range or in another consumer still
      // count exactly. In-place withdrawal keeps every relation indexed.
      let partial = director.revokeRangePermissions(
        consumer: consumer, virtualBase: 0x1000, virtualSize: 0x1000,
        scope: .executeConsumers)
      XCTAssertEqual(partial.relations, 1)
      XCTAssertEqual(partial.executeRevoked, 1)
      XCTAssertEqual(partial.handoffRefusals, 0)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 3)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.executeConsumers, 2)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.state, .transferRequested)

      let remaining = director.revokeRangePermissions(
        consumer: consumer, virtualBase: 0x2000, virtualSize: 0x1000,
        scope: .executeConsumers)
      XCTAssertEqual(remaining.relations, 1)
      XCTAssertEqual(remaining.executeRevoked, 1)
      XCTAssertEqual(remaining.handoffRefusals, 0)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 3)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.executeConsumers, 1)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.state, .transferRequested)
      XCTAssertNotNil(
        director.shares.lookup(backingID, consumer: otherConsumer, virtualAddress: 0x1000))
    }
  }

  func testProtectionRevocationReportsUncoordinatedIndexLedgerState() {
    withDirector { director in
      // The share index alone can represent a relation only for diagnostic or
      // pre-coordination use. The director's protection composition must not
      // silently pretend its backing count moved when no ledger admission
      // ever existed; the refusal is explicit invariant evidence.
      guard let share = director.shares.insert(
        backingID, consumer: consumer, virtualAddress: 0x1000,
        write: true, execute: false)
      else { return XCTFail("insert") }
      let report = director.revokeRangePermissions(
        consumer: consumer, virtualBase: 0x1000, virtualSize: 0x1000,
        scope: .writableConsumers)
      XCTAssertEqual(report.relations, 1)
      XCTAssertEqual(report.writeRevoked, 1)
      XCTAssertEqual(report.handoffRefusals, 1)
      XCTAssertEqual(director.shares.entry(for: share)?.writePublished, false)
      XCTAssertNil(director.handoffs.snapshot(of: backingID))
    }
  }

  func testPublicationProofWithMoreAuthorityThanTheStepIsNeverIndexed() {
    withDirector { director in
      let share = admit(director, kind: .copyOnWrite, virtualAddress: 0x3000, write: false)
      guard case .transaction(let transaction, _) = director.begin(
        request(access: .write), lookup: mapping(kind: .copyOnWrite))
      else { return XCTFail("expected transaction") }
      XCTAssertEqual(director.completeRevokedTranslation(share), .ready)
      _ = director.finishRevocation(transaction, complete: true)
      let copiedID = VirtBackingIdentity(object: 71, page: 2, backing: 85002)
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedWithoutLease(copiedID, tags: false), mappingEpoch: 1)
      guard case .publish = advanced.step else { return XCTFail("expected publish") }

      // A translation whose access bits are not the step's is not the
      // resolution's publication in either direction: authority the index
      // does not count escapes its revocation class, and authority withheld
      // means the operation completed for a translation that never happened.
      XCTAssertEqual(
        director.finishPublication(
          transaction, published: true, pageBase: 0x1000, consumer: consumer,
          permission: .readOnly),
        .terminal(.tablesRefused))
      XCTAssertNil(director.shares.lookup(copiedID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertNil(director.handoffs.snapshot(of: copiedID))
    }
  }

  func testDropConsumerIsOneExactChainPassUnderCollisionFanout() {
    let targetCount = 32
    let foreignCount = 64
    let capacity = targetCount + foreignCount
    withDirector(shareCapacity: capacity) { director in
      for index in 0..<targetCount {
        _ = admit(
          director, kind: .resident, virtualAddress: UInt64(0x10_000 + index * 0x1000),
          write: index == 0)
      }
      let foreign = collidingCPUConsumers(capacity: capacity, count: foreignCount)
      XCTAssertEqual(foreign.count, foreignCount)
      for (index, foreignConsumer) in foreign.enumerated() {
        _ = admit(
          director, kind: .resident, consumer: foreignConsumer,
          virtualAddress: UInt64(0x200_000 + index * 0x1000), write: false)
      }

      // Every foreign consumer was chosen in the target's hash bucket and
      // inserted after the target's translations, so the exact chain is a
      // foreign prefix followed by every target relation. Repeating head
      // scans would multiply that prefix by every target removed; correct
      // teardown pays the chain once.
      let chainNodes = director.shares.consumerChainProbeCount(consumer)
      XCTAssertEqual(chainNodes, targetCount + foreignCount)
      XCTAssertEqual(director.dropConsumer(consumer), targetCount)
      XCTAssertEqual(director.consumerTeardownProbeCount(), chainNodes)
      XCTAssertEqual(director.shares.activeCount(), foreignCount)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, foreignCount)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
      if let firstForeign = foreign.first {
        XCTAssertNotNil(
          director.shares.lookup(
            backingID, consumer: firstForeign, virtualAddress: 0x200_000))
      }
    }
  }

}
