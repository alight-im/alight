import TarwinMMVirt
import XCTest

final class VirtTranslationRevocationBatchTests: XCTestCase {
  private let backingID = VirtBackingIdentity(object: 91, page: 4, backing: 91004)

  private func withDirector(
    shareCapacity: Int = 40, handoffCapacity: Int = 4, transactionCapacity: Int = 2,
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

  private func admit(
    _ director: borrowing VirtFaultDirector,
    consumer: VirtConsumer? = nil,
    virtualAddress: UInt64,
    write: Bool,
    kind: VirtBackingKind = .copyOnWrite,
    lease: VirtPagerLease? = nil
  ) -> VirtShareHandle {
    let admitted = consumer ?? VirtConsumer.cpu(addressSpace: 9)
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

  /// Find one resident-frame backing key landing in `backingID`'s fixed hash
  /// bucket at the given table capacity. The search uses the index's observable
  /// chain length rather than duplicating its hash function.
  private func collidingResidentIdentity(capacity: Int) -> VirtBackingIdentity? {
    var records = [VirtShareRecord](repeating: VirtShareRecord(), count: capacity)
    var state = VirtShareIndexState()
    var found: VirtBackingIdentity? = nil
    records.withUnsafeMutableBufferPointer { buffer in
      let index = VirtShareIndex(records: buffer, state: &state)
      guard index.insert(
        backingID, consumer: VirtConsumer.cpu(addressSpace: 70), virtualAddress: 0x1000,
        write: false, execute: false) != nil
      else { return }
      let targetChainLength = index.backingChainProbeCount(backingID)
      var serial: UInt64 = 1
      while found == nil && serial < 8192 {
        let candidate = VirtBackingIdentity(
          object: 71, page: 0, backing: .residentFrame(serial))
        if let handle = index.insert(
          candidate, consumer: VirtConsumer.cpu(addressSpace: 71),
          virtualAddress: 0x2000 &+ serial, write: false, execute: false)
        {
          if index.backingChainProbeCount(backingID) > targetChainLength {
            found = candidate
          } else {
            _ = index.remove(handle)
          }
        }
        serial += 1
      }
    }
    return found
  }

  func testBatchDrainsEveryConsumerOnlyAfterFixedTargetCollection() {
    withDirector { director in
      let device = VirtConsumer.deviceTranslatedAccess(device: 4, pasid: 8, addressSpace: 9)
      let first = admit(director, virtualAddress: 0x2000, write: true)
      let second = admit(
        director, consumer: VirtConsumer.cpu(addressSpace: 10), virtualAddress: 0x7000,
        write: false)
      let third = admit(director, consumer: device, virtualAddress: 0xa000, write: false)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .compression),
        .revokeRequired(3))

      var invalidated: [VirtShareHandle] = []
      let report = director.executeTranslationRevocationBatch(
        backingID, scope: .allConsumers,
        invalidate: { target in
          // No completion has happened before the first invalidation, and the
          // snapshots were collected before mutation began: the reverse index
          // still names every original target at the first machine operation.
          if invalidated.isEmpty {
            XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 3)
          }
          invalidated.append(target.handle)
          return true
        })

      XCTAssertEqual(report.targetCount, 3)
      XCTAssertEqual(report.attempted, 3)
      XCTAssertEqual(report.invalidated, 3)
      XCTAssertEqual(report.completed, 3)
      XCTAssertEqual(report.failed, 0)
      XCTAssertTrue(report.exhaustedTargets)
      XCTAssertFalse(translationRevocationBatchWorkRemains(report))
      XCTAssertEqual(report.lastStatus, .ready)
      XCTAssertEqual(Set(invalidated.map(\.slot)), Set([first.slot, second.slot, third.slot]))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 0)
      XCTAssertEqual(
        director.handoffs.snapshot(of: backingID)?.state, .readyForMutation)
      XCTAssertEqual(director.shares.activeCount(), 0)
    }
  }

  func testFullBatchLeavesBoundedRemainderForNextQuantum() {
    withDirector(shareCapacity: 40) { director in
      for index in 0..<33 {
        _ = admit(
          director, virtualAddress: UInt64(0x1000 * (index + 2)), write: index == 0)
      }
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .swapOut),
        .revokeRequired(33))

      let first = director.executeTranslationRevocationBatch(
        backingID, scope: .allConsumers, invalidate: { _ in true })
      XCTAssertEqual(first.targetCount, 32)
      XCTAssertEqual(first.completed, 32)
      XCTAssertFalse(first.exhaustedTargets)
      XCTAssertTrue(translationRevocationBatchWorkRemains(first))
      XCTAssertEqual(first.lastStatus, .revokeRequired(1))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 1)

      let second = director.executeTranslationRevocationBatch(
        backingID, scope: .allConsumers, invalidate: { _ in true })
      XCTAssertEqual(second.targetCount, 1)
      XCTAssertEqual(second.completed, 1)
      XCTAssertTrue(second.exhaustedTargets)
      XCTAssertFalse(translationRevocationBatchWorkRemains(second))
      XCTAssertEqual(second.lastStatus, .ready)
      XCTAssertEqual(
        director.handoffs.snapshot(of: backingID)?.state, .readyForMutation)
    }
  }

  func testRefusalStopsBatchAndLeavesTheRefusedTranslationIndexed() {
    withDirector { director in
      _ = admit(director, virtualAddress: 0x2000, write: true)
      _ = admit(director, virtualAddress: 0x3000, write: false)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .compression),
        .revokeRequired(2))

      var calls = 0
      let report = director.executeTranslationRevocationBatch(
        backingID, scope: .allConsumers,
        invalidate: { _ in
          calls += 1
          return calls == 1
        })

      XCTAssertEqual(calls, 2)
      XCTAssertEqual(report.targetCount, 2)
      XCTAssertEqual(report.attempted, 2)
      XCTAssertEqual(report.invalidated, 1)
      XCTAssertEqual(report.completed, 1)
      XCTAssertEqual(report.failed, 1)
      XCTAssertTrue(report.invalidationRefused)
      XCTAssertFalse(translationRevocationBatchWorkRemains(report))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 1)
      XCTAssertEqual(report.lastStatus, .revokeRequired(1))
      guard let refused = report.target(1) else { return XCTFail("refused target evidence") }
      XCTAssertNotNil(director.shares.entry(for: refused.handle))
    }
  }


  func testBatchDrainsAFaultRevocationBeforeBackingRestore() {
    withDirector { director in
      _ = admit(director, virtualAddress: 0x2000, write: true)
      _ = admit(
        director, consumer: VirtConsumer.cpu(addressSpace: 12), virtualAddress: 0x8000,
        write: false)
      let request = VirtFaultRequest(
        consumer: VirtConsumer.cpu(addressSpace: 9), address: 0x1000, access: .write,
        origin: .user, cause: .translation, userBits: 47, pageSize: 4096,
        architecture: .x64)
      let lookup = VirtMappingLookup.mapping(
        VirtMappingSnapshot(
          base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
          backing: VirtBackingSnapshot(
            identity: backingID, kind: .copyOnWrite, exclusive: false), mappingEpoch: 1))

      let started = director.begin(request, lookup: lookup)
      guard case .transaction(let transaction, .revokeTranslations(backingID, .allConsumers)) = started
      else { return XCTFail("copy-on-write fault must begin with revocation") }

      guard let report = director.executeTranslationRevocationBatch(
        transaction, invalidate: { _ in true })
      else { return XCTFail("transaction revocation batch must be valid") }
      XCTAssertEqual(report.completed, 2)
      XCTAssertTrue(report.exhaustedTargets)
      guard case .restoreBacking(.copyOnWrite, backingID) = director.finishRevocation(
        transaction, complete: true)
      else { return XCTFail("drained batched revocation must admit backing restore") }
    }
  }

  func testScopedBatchKeepsReadOnlyConsumersAndDrainsWritableAuthority() {
    withDirector { director in
      _ = admit(director, virtualAddress: 0x2000, write: false)
      let writer = admit(
        director, consumer: VirtConsumer.cpu(addressSpace: 11), virtualAddress: 0x5000,
        write: true)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(1))

      let report = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, invalidate: { _ in true })

      XCTAssertEqual(report.targetCount, 1)
      XCTAssertEqual(report.target(0)?.handle, writer)
      XCTAssertEqual(report.completed, 1)
      XCTAssertTrue(report.exhaustedTargets)
      XCTAssertEqual(report.lastStatus, .ready)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 1)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
      XCTAssertEqual(director.shares.activeCount(), 1)
    }
  }

  func testScopedFaultCompletionProofDoesNotWalkRemainingSharingFanout() {
    withDirector(shareCapacity: 40) { director in
      let downgradedLease = VirtPagerLease(token: 91, physical: 9100)
      let writableBeforeDowngrade = VirtPagerLease(token: 91, physical: 9100, write: true)
      _ = admit(
        director, virtualAddress: 0x2000, write: true, kind: .fileShared,
        lease: writableBeforeDowngrade)
      for index in 0..<32 {
        _ = admit(
          director, consumer: VirtConsumer.cpu(addressSpace: UInt64(20 + index)),
          virtualAddress: UInt64(0x3000 + index * 0x1000), write: false,
          kind: .fileShared, lease: writableBeforeDowngrade)
      }
      let request = VirtFaultRequest(
        consumer: VirtConsumer.cpu(addressSpace: 30), address: 0x1000, access: .write,
        origin: .user, cause: .translation, userBits: 47, pageSize: 4096,
        architecture: .x64)
      let lookup = VirtMappingLookup.mapping(
        VirtMappingSnapshot(
          base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
          backing: VirtBackingSnapshot(
            identity: backingID, kind: .fileShared, exclusive: false,
            lease: downgradedLease), mappingEpoch: 1))

      let started = director.begin(request, lookup: lookup)
      guard case .transaction(let transaction, .revokeTranslations(backingID, .writableConsumers)) = started
      else { return XCTFail("shared-file write fault must begin with scoped revocation") }

      let report = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, invalidate: { _ in true })
      XCTAssertEqual(report.targetCount, 1)
      XCTAssertEqual(report.completed, 1)
      // The writer was inserted first and every read-only consumer after it,
      // so scoped collection had to pass the whole exact backing chain before
      // reaching it. Completion must not repeat that fan-out walk.
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 33)

      guard case .restoreBacking(.pagerWriteUpgrade, backingID) = director.finishRevocation(
        transaction, complete: true)
      else { return XCTFail("scoped revocation drain must admit backing restore") }
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 33)
      XCTAssertEqual(director.shares.activeCount(), 32)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 32)
    }
  }

  func testCursorDoesNotRescanNonTargetPrefixAcrossSparseScopedQuanta() {
    withDirector(shareCapacity: 160) { director in
      // Insert writers first and readers second. Chain order is newest first,
      // so the exact backing chain has a large read-only prefix followed by
      // all writable revocation targets. The first quantum must pass that
      // prefix once; later quanta must resume at the remaining writers rather
      // than paying the prefix again.
      for index in 0..<64 {
        _ = admit(
          director, virtualAddress: UInt64(0x20_000 + index * 0x1000), write: true)
      }
      for index in 0..<64 {
        _ = admit(
          director, virtualAddress: UInt64(0x120_000 + index * 0x1000), write: false)
      }
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(64))

      var cursor = VirtTranslationRevocationCursor()
      let first = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(first.targetCount, 32)
      XCTAssertEqual(first.completed, 32)
      XCTAssertFalse(first.exhaustedTargets)
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 96)

      let second = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(second.targetCount, 32)
      XCTAssertEqual(second.completed, 32)
      XCTAssertTrue(second.exhaustedTargets)
      XCTAssertFalse(translationRevocationBatchWorkRemains(second))
      XCTAssertEqual(second.lastStatus, .ready)
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 32)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 64)
      XCTAssertEqual(director.shares.activeCount(), 64)
    }
  }

  func testRefusalRewindsCursorToTheRefusedTargetOnly() {
    withDirector(shareCapacity: 48) { director in
      for index in 0..<3 {
        _ = admit(
          director, virtualAddress: UInt64(0x20_000 + index * 0x1000), write: true)
      }
      for index in 0..<32 {
        _ = admit(
          director, virtualAddress: UInt64(0x60_000 + index * 0x1000), write: false)
      }
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(3))

      var cursor = VirtTranslationRevocationCursor()
      var calls = 0
      let refused = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor,
        invalidate: { _ in
          calls += 1
          return calls != 2
        })
      XCTAssertEqual(refused.targetCount, 3)
      XCTAssertEqual(refused.completed, 1)
      XCTAssertEqual(refused.failed, 1)
      XCTAssertTrue(refused.invalidationRefused)
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 35)

      let retried = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(retried.targetCount, 2)
      XCTAssertEqual(retried.completed, 2)
      XCTAssertTrue(retried.exhaustedTargets)
      XCTAssertEqual(retried.lastStatus, .ready)
      // The retry resumed at the refused writer: the already invalidated
      // writer and the read-only prefix were not walked again.
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 2)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
    }
  }

  func testCancellationInvalidatesCursorAcrossANewTransferAttempt() {
    withDirector(shareCapacity: 64) { director in
      for index in 0..<40 {
        _ = admit(
          director, virtualAddress: UInt64(0x20_000 + index * 0x1000), write: true)
      }
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(40))

      var cursor = VirtTranslationRevocationCursor()
      let first = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(first.completed, 32)
      XCTAssertFalse(first.exhaustedTargets)
      XCTAssertTrue(director.cancelBackingTransfer(backingID, mutation: .protectToReadExecute))

      // Cancellation reopens admission. A writable consumer published now is
      // inserted ahead of the old cursor position, so only transfer-epoch
      // keying can prevent that cursor from skipping it on the next attempt.
      _ = admit(director, virtualAddress: 0x80_000, write: true)
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(9))

      let second = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(second.targetCount, 9)
      XCTAssertEqual(second.completed, 9)
      XCTAssertTrue(second.exhaustedTargets)
      XCTAssertEqual(second.lastStatus, .ready)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
    }
  }

  func testScanLimitBoundsSparseFanoutAndCursorContinues() {
    withDirector(shareCapacity: 208) { director in
      // Writers are inserted first and readers second, so the newest-first
      // backing chain is a long read-only prefix before every writable target.
      // One revocation quantum must not hold the memory owner through that
      // whole prefix merely because no target has appeared yet.
      for index in 0..<32 {
        _ = admit(
          director, virtualAddress: UInt64(0x20_000 + index * 0x1000), write: true)
      }
      for index in 0..<160 {
        _ = admit(
          director, virtualAddress: UInt64(0x120_000 + index * 0x1000), write: false)
      }
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(32))

      var cursor = VirtTranslationRevocationCursor()
      let first = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(first.targetCount, 0)
      XCTAssertEqual(first.completed, 0)
      XCTAssertEqual(first.failed, 0)
      XCTAssertFalse(first.exhaustedTargets)
      XCTAssertTrue(translationRevocationBatchWorkRemains(first))
      XCTAssertEqual(
        director.shares.revocationTargetProbeCount(), Int(translationRevocationScanLimit()))
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 32)

      let second = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(second.targetCount, 32)
      XCTAssertEqual(second.completed, 32)
      XCTAssertTrue(second.exhaustedTargets)
      XCTAssertFalse(translationRevocationBatchWorkRemains(second))
      // The cursor resumed at the unread chain node: 32 readers remained from
      // the first bounded scan, followed by the 32 writable targets.
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 64)
      XCTAssertEqual(second.lastStatus, .ready)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, 160)
      XCTAssertEqual(director.shares.activeCount(), 160)
    }
  }

  func testCursorResumesThroughHashCollisionNodes() {
    let scanLimit = Int(translationRevocationScanLimit())
    let capacity = scanLimit + 64
    guard let alien = collidingResidentIdentity(capacity: capacity)
    else { return XCTFail("no colliding resident backing key found") }

    withDirector(shareCapacity: capacity) { director in
      // Chain order is newest first. After setup it is exactly: scanLimit
      // read-only target-backing nodes, one hash-colliding alien node, then
      // every writable target. The first scan stops with the alien node as
      // its first unexamined position, so a cursor that requires target
      // identity at the resume node would restart forever on the readers.
      for index in 0..<32 {
        _ = admit(
          director, virtualAddress: UInt64(0x20_000 + index * 0x1000), write: true)
      }
      guard let alienHandoff = director.handoffs.openForPublication(
        alien, kind: .resident, lease: nil),
        director.handoffs.publish(alienHandoff, write: false),
        director.shares.insert(
          alien, consumer: VirtConsumer.cpu(addressSpace: 72), virtualAddress: 0x9000,
          write: false, execute: false) != nil
      else { return XCTFail("failed to admit hash-colliding translation") }
      for index in 0..<scanLimit {
        _ = admit(
          director, virtualAddress: UInt64(0x120_000 + index * 0x1000), write: false)
      }
      XCTAssertEqual(
        director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .protectToReadExecute),
        .revokeRequired(32))

      var cursor = VirtTranslationRevocationCursor()
      let first = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(first.targetCount, 0)
      XCTAssertFalse(first.exhaustedTargets)
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), scanLimit)

      let second = director.executeTranslationRevocationBatch(
        backingID, scope: .writableConsumers, cursor: &cursor, invalidate: { _ in true })
      XCTAssertEqual(second.targetCount, 32)
      XCTAssertEqual(second.completed, 32)
      XCTAssertTrue(second.exhaustedTargets)
      // Resuming at the valid hash-colliding chain node costs that node plus
      // the writers behind it, not another scanLimit-node reader prefix.
      XCTAssertEqual(director.shares.revocationTargetProbeCount(), 33)
      XCTAssertEqual(second.lastStatus, .ready)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.writeConsumers, 0)
      XCTAssertEqual(director.handoffs.snapshot(of: backingID)?.consumers, scanLimit)
      XCTAssertEqual(director.shares.activeCount(), scanLimit + 1)
    }
  }

}
