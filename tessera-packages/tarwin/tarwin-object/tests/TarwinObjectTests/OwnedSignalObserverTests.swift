import TarwinObject
import XCTest

private func ownedObserverPort(_ value: UInt64) -> UnsafeRawPointer {
  UnsafeRawPointer(bitPattern: UInt(value))!
}

private func withOwnedObserverSet(
  capacity: Int, buckets: Int,
  _ body: (borrowing SignalObserverSet) -> Void
) {
  let storage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: capacity)
  storage.initialize(repeating: SignalObserver())
  let state = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
  state.initialize(to: SignalObserverState())
  let bucketStorage = UnsafeMutableBufferPointer<SignalObserverHandleBucket>.allocate(
    capacity: buckets)
  bucketStorage.initialize(repeating: SignalObserverHandleBucket())
  defer {
    storage.deinitialize()
    storage.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    bucketStorage.deinitialize()
    bucketStorage.deallocate()
  }
  let set = SignalObserverSet(
    observers: storage, state: state, handleBuckets: bucketStorage)!
  body(set)
}

final class OwnedSignalObserverTests: XCTestCase {
  func testCloseCancelsOnlyWaitsAdmittedThroughTheExactHandle() {
    withOwnedObserverSet(capacity: 6, buckets: 4) { set in
      let port = ownedObserverPort(0xa000)
      for (key, owner, handle) in [
        (UInt64(1), UInt64(77), UInt64(100)),
        (UInt64(2), UInt64(77), UInt64(100)),
        (UInt64(3), UInt64(77), UInt64(101)),
        (UInt64(4), UInt64(78), UInt64(100)),
      ] {
        guard case .armed(_, delivered: false) = set.armOwned(
          signals: 4, mode: .once, port: port, key: key,
          handleOwner: owner, handle: handle, currentSignals: 0, post: { _ in })
        else { return XCTFail("owned observer \(key) did not arm") }
      }
      guard case .armed(_, delivered: false) = set.arm(
        signals: 4, mode: .once, port: port, key: 5,
        currentSignals: 0, post: { _ in })
      else { return XCTFail("kernel-owned observer did not arm") }

      var ended: [UInt64] = []
      XCTAssertEqual(
        set.cancelHandle(owner: 77, handle: 100) { ended.append($0.key) }, 2)
      XCTAssertEqual(ended, [1, 2])
      XCTAssertEqual(set.armedCount(), 3)

      ended.removeAll()
      XCTAssertEqual(
        set.cancelHandle(owner: 77, handle: 100) { ended.append($0.key) }, 0)
      XCTAssertTrue(ended.isEmpty)

      var drained: [UInt64] = []
      set.drain { drained.append($0.key) }
      XCTAssertEqual(drained, [3, 4, 5])
    }
  }

  func testRightsDowngradeCancelsWaitsOnlyWhenWaitIsWithdrawn() {
    withOwnedObserverSet(capacity: 3, buckets: 2) { set in
      let port = ownedObserverPort(0xd000)
      for key in [UInt64(1), 2] {
        guard case .armed(_, delivered: false) = set.armOwned(
          signals: 4, mode: .once, port: port, key: key,
          handleOwner: 77, handle: 100, currentSignals: 0, post: { _ in })
        else { return XCTFail("owned observer did not arm") }
      }

      var ended: [UInt64] = []
      XCTAssertEqual(
        set.downgradeHandle(
          owner: 77, handle: 100, revokedRights: TarwinRights.read
        ) { ended.append($0.key) }, 0)
      XCTAssertTrue(ended.isEmpty)
      XCTAssertEqual(set.armedCount(), 2)

      XCTAssertEqual(
        set.downgradeHandle(
          owner: 77, handle: 100,
          revokedRights: TarwinRights.wait | TarwinRights.read
        ) { ended.append($0.key) }, 2)
      XCTAssertEqual(ended, [1, 2])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testReplacementMigrationWithOneSharedBucketMigratesEverySurvivorOnce() {
    withOwnedObserverSet(capacity: 3, buckets: 1) { set in
      let port = ownedObserverPort(0xf000)
      for key in [UInt64(1), 2] {
        guard case .armed(_, delivered: false) = set.armOwned(
          signals: 4, mode: .once, port: port, key: key,
          handleOwner: 77, handle: 100, currentSignals: 0, post: { _ in })
        else { return XCTFail("owned observer \(key) did not arm") }
      }
      guard case .armed(_, delivered: false) = set.armOwned(
        signals: 4, mode: .once, port: port, key: 3,
        handleOwner: 77, handle: 200, currentSignals: 0, post: { _ in })
      else { return XCTFail("unrelated observer did not arm") }

      XCTAssertEqual(set.migrateHandle(owner: 77, handle: 100, replacement: 101), 2)
      XCTAssertEqual(set.armedCount(), 3)

      var oldEnds: [UInt64] = []
      XCTAssertEqual(
        set.cancelHandle(owner: 77, handle: 100) { oldEnds.append($0.key) }, 0)
      XCTAssertTrue(oldEnds.isEmpty)

      var replacementEnds: [UInt64] = []
      XCTAssertEqual(
        set.cancelHandle(owner: 77, handle: 101) { replacementEnds.append($0.key) }, 2)
      XCTAssertEqual(replacementEnds, [1, 2])

      var unrelatedEnds: [UInt64] = []
      XCTAssertEqual(
        set.cancelHandle(owner: 77, handle: 200) { unrelatedEnds.append($0.key) }, 1)
      XCTAssertEqual(unrelatedEnds, [3])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testReplacementMigrationMergesYoungerReplacementObserverAfterSurvivors() {
    withOwnedObserverSet(capacity: 3, buckets: 8) { set in
      let port = ownedObserverPort(0xf100)
      for key in [UInt64(1), 2] {
        guard case .armed(_, delivered: false) = set.armOwned(
          signals: 4, mode: .once, port: port, key: key,
          handleOwner: 77, handle: 100, currentSignals: 0, post: { _ in })
        else { return XCTFail("survivor observer did not arm") }
      }
      guard case .armed(_, delivered: false) = set.armOwned(
        signals: 4, mode: .once, port: port, key: 3,
        handleOwner: 77, handle: 101, currentSignals: 0, post: { _ in })
      else { return XCTFail("replacement observer did not arm") }

      XCTAssertEqual(set.migrateHandle(owner: 77, handle: 100, replacement: 101), 2)
      var ends: [UInt64] = []
      XCTAssertEqual(set.cancelHandle(owner: 77, handle: 101) { ends.append($0.key) }, 3)
      XCTAssertEqual(ends, [1, 2, 3])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testObjectLifetimeOwnedArmAndCloseObserverEdge() {
    withOwnedObserverSet(capacity: 4, buckets: 4) { set in
      let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      header.initialize(
        to: ObjectHeader(
          source: KoidSource(), ownerJob: 1, kind: TarwinKind.event,
          maximumRights: TarwinRights.wait | TarwinRights.signal)!)
      defer {
        header.deinitialize(count: 1)
        header.deallocate()
      }

      guard case .armed(_, delivered: false) = ObjectLifetime.armOwnedObserver(
        header: header.pointee, observers: set,
        signals: TarwinSignal.signaled, mode: .once,
        port: ownedObserverPort(0xb000), key: 44,
        handleOwner: 77, handle: 100, post: { _ in })
      else { return XCTFail("object lifetime did not arm the owned observer") }

      var ended: [UInt64] = []
      XCTAssertEqual(
        ObjectLifetime.closeHandleObservers(
          observers: set, owner: 77, handle: 100
        ) { ended.append($0.key) }, 1)
      XCTAssertEqual(ended, [44])
    }
  }


  func testTerminalPostingAndCancellationEndCarryExactOwnershipEvidence() {
    withOwnedObserverSet(capacity: 3, buckets: 2) { set in
      let port = ownedObserverPort(0xe000)
      guard case .armed(_, delivered: false) = set.armOwned(
        signals: 4, mode: .once, port: port, key: 70,
        handleOwner: 77, handle: 100, currentSignals: 0, post: { _ in })
      else { return XCTFail("one-shot observer did not arm") }
      var postings: [SignalPosting] = []
      set.signalChanged(4) { postings.append($0) }
      XCTAssertEqual(postings.count, 1)
      XCTAssertEqual(postings.first?.handleOwner, 77)
      XCTAssertEqual(postings.first?.handle, 100)
      XCTAssertEqual(postings.first?.terminal, true)

      guard case .armed(let repeating, delivered: false) = set.armOwned(
        signals: 4, mode: .repeating, port: port, key: 71,
        handleOwner: 78, handle: 101, currentSignals: 0, post: { _ in })
      else { return XCTFail("repeating observer did not arm") }
      guard let end = set.cancel(repeating) else { return XCTFail("cancel lost observer") }
      XCTAssertEqual(end.handleOwner, 78)
      XCTAssertEqual(end.handle, 101)
      XCTAssertFalse(end.completionInFlight)
    }
  }

  /// Same-bucket replacement is the adversarial modulo-collision case for the
  /// observer registry. The correct scan remains linear in the observers it
  /// migrates; relinking underneath the scan cursor would never finish this
  /// repeated workload.
  func testSameBucketReplacementMigrationBenchmarkAtObjectObserverScale() {
    let capacity = 1024
    withOwnedObserverSet(capacity: capacity, buckets: 1) { set in
      let port = ownedObserverPort(0xf800)
      var migrated = 0
      measureKernelOperations {
        for key in 0..<capacity {
          guard case .armed(_, delivered: false) = set.armOwned(
            signals: 4, mode: .once, port: port, key: UInt64(key),
            handleOwner: 77, handle: 100,
            currentSignals: 0, post: { _ in })
          else {
            XCTFail("target observer did not arm")
            return
          }
        }
        XCTAssertEqual(set.migrateHandle(owner: 77, handle: 100, replacement: 101), capacity)
        migrated += capacity
        XCTAssertEqual(set.cancelHandle(owner: 77, handle: 101) { _ in }, capacity)
        XCTAssertEqual(set.armedCount(), 0)
      }
      XCTAssertNotEqual(migrated, 0)
    }
  }

  func testExactHandleCancellationBenchmarkAtObjectObserverScale() {
    withOwnedObserverSet(capacity: 4096, buckets: 1024) { set in
      let port = ownedObserverPort(0xc000)
      for key in 0..<2048 {
        guard case .armed(_, delivered: false) = set.armOwned(
          signals: 4, mode: .once, port: port, key: UInt64(key),
          handleOwner: 77, handle: UInt64(200 + key),
          currentSignals: 0, post: { _ in })
        else { return XCTFail("scale population did not arm") }
      }

      var noiseCancelled = 0
      _ = set.cancelHandle(owner: 78, handle: 999) { _ in noiseCancelled += 1 }
      XCTAssertEqual(noiseCancelled, 0)
      XCTAssertEqual(set.armedCount(), 2048)

      measureKernelOperations {
        for key in 0..<512 {
          guard case .armed(_, delivered: false) = set.armOwned(
            signals: 4, mode: .once, port: port, key: UInt64(key),
            handleOwner: 77, handle: 100,
            currentSignals: 0, post: { _ in })
          else {
            XCTFail("target observer did not arm")
            return
          }
        }
        XCTAssertEqual(
          set.cancelHandle(owner: 77, handle: 100) { _ in }, 512)
      }
      XCTAssertEqual(set.armedCount(), 2048)
    }
  }
}
