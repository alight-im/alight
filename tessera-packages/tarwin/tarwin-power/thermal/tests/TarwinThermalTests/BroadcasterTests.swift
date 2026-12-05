import TarwinPower
import TarwinThermal
import XCTest

func withThermalBroadcaster<Result>(
  _ capacity: Int, _ body: (inout ThermalPressureBroadcaster) throws -> Result
) rethrows -> Result {
  var slots = [ThermalSubscriberSlot](repeating: ThermalSubscriberSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var ownerBuckets = [Int](repeating: -1, count: bucketCount)
  var subscriberBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotStorage in
    try ownerBuckets.withUnsafeMutableBufferPointer { ownerStorage in
      try subscriberBuckets.withUnsafeMutableBufferPointer { subscriberStorage in
        var broadcaster = ThermalPressureBroadcaster(
          slots: slotStorage, ownerBuckets: ownerStorage,
          subscriberBuckets: subscriberStorage)!
        return try body(&broadcaster)
      }
    }
  }
}

final class ThermalPressureBroadcasterTests: XCTestCase {
  private func evaluation(_ band: ThermalBand, complete: Bool = true) -> ThermalZoneEvaluation {
    ThermalZoneEvaluation(
      band: band, zoneCount: 1, skinZoneCount: 0, staleCount: complete ? 0 : 1,
      complete: complete)
  }

  func testRegistrationAuthorityGenerationsDuplicatesAndCapacity() {
    withThermalBroadcaster(2) { broadcaster in
      XCTAssertEqual(broadcaster.register(owner: 0, subscriber: 10), 0)
      XCTAssertEqual(broadcaster.register(owner: 7, subscriber: 0), 0)
      let first = broadcaster.register(owner: 7, subscriber: 10)
      let other = broadcaster.register(owner: 8, subscriber: 11)
      XCTAssertNotEqual(first, 0)
      XCTAssertNotEqual(other, 0)
      XCTAssertEqual(broadcaster.register(owner: 9, subscriber: 12), 0)
      XCTAssertEqual(broadcaster.register(owner: 9, subscriber: 10), 0)
      XCTAssertEqual(broadcaster.count, 2)

      XCTAssertFalse(broadcaster.unregister(owner: 8, id: first))
      XCTAssertTrue(broadcaster.unregister(owner: 7, id: first))
      XCTAssertFalse(broadcaster.unregister(owner: 7, id: first))
      let replacement = broadcaster.register(owner: 9, subscriber: 12)
      XCTAssertNotEqual(replacement, 0)
      XCTAssertNotEqual(replacement, first)
      XCTAssertNil(broadcaster.subscription(id: first))
      XCTAssertEqual(broadcaster.subscription(id: replacement)?.owner, 9)
      XCTAssertEqual(broadcaster.subscription(id: replacement)?.subscriber, 12)
      XCTAssertEqual(broadcaster.count, 2)
    }
  }

  func testPublicationIsBoundedAndOnlyVisibleChangesPendSubscribers() {
    withThermalBroadcaster(3) { broadcaster in
      let first = broadcaster.register(owner: 7, subscriber: 10)
      let second = broadcaster.register(owner: 7, subscriber: 11)
      XCTAssertNotEqual(first, 0)
      XCTAssertNotEqual(second, 0)

      let publication = broadcaster.publishChange(
        evaluation: evaluation(.fair), evaluatedAt: 100)
      XCTAssertTrue(publication.changed)
      XCTAssertEqual(publication.newlyPending, 2)
      XCTAssertEqual(publication.pending, 2)
      XCTAssertEqual(publication.sequence, 1)
      XCTAssertEqual(broadcaster.currentNotice?.level, 1)
      XCTAssertEqual(broadcaster.currentNotice?.evaluatedAt, 100)
      XCTAssertEqual(broadcaster.currentNotice?.complete, true)

      let repeated = broadcaster.publishChange(
        evaluation: evaluation(.fair), evaluatedAt: 200)
      XCTAssertFalse(repeated.changed)
      XCTAssertEqual(repeated.newlyPending, 0)
      XCTAssertEqual(repeated.sequence, 1)

      var delivered: [(UInt64, UInt32, UInt64)] = []
      let firstBatch = broadcaster.drain(limit: 1) { subscriber, notice in
        delivered.append((subscriber, notice.level, notice.sequence))
        return .delivered
      }
      XCTAssertEqual(firstBatch.attempted, 1)
      XCTAssertEqual(firstBatch.delivered, 1)
      XCTAssertEqual(firstBatch.remaining, 1)
      let secondBatch = broadcaster.drain(limit: 8) { subscriber, notice in
        delivered.append((subscriber, notice.level, notice.sequence))
        return .delivered
      }
      XCTAssertEqual(secondBatch.delivered, 1)
      XCTAssertEqual(secondBatch.remaining, 0)
      XCTAssertEqual(delivered.map { $0.0 }, [10, 11])
      XCTAssertEqual(delivered.map { $0.1 }, [1, 1])
      XCTAssertEqual(delivered.map { $0.2 }, [1, 1])
      XCTAssertEqual(broadcaster.pendingCount, 0)
    }
  }

  func testTransitionsCoalesceToTheNewestPressureState() {
    withThermalBroadcaster(2) { broadcaster in
      XCTAssertNotEqual(broadcaster.register(owner: 7, subscriber: 10), 0)
      XCTAssertTrue(
        broadcaster.publishChange(evaluation: evaluation(.fair), evaluatedAt: 100).changed)
      XCTAssertTrue(
        broadcaster.publishChange(evaluation: evaluation(.critical), evaluatedAt: 130).changed)

      var notices: [ThermalPressureNotice] = []
      let batch = broadcaster.drain(limit: 4) { _, notice in
        notices.append(notice)
        return .delivered
      }
      XCTAssertEqual(batch.attempted, 1)
      XCTAssertEqual(batch.delivered, 1)
      XCTAssertEqual(batch.coalesced, 1)
      XCTAssertEqual(notices.count, 1)
      XCTAssertEqual(notices.first?.band, .critical)
      XCTAssertEqual(notices.first?.level, 3)
      XCTAssertEqual(notices.first?.sequence, 2)
      XCTAssertEqual(notices.first?.evaluatedAt, 130)
    }
  }

  func testBackpressureRetriesAtTheTailWithoutStarvingOtherSubscribers() {
    withThermalBroadcaster(3) { broadcaster in
      XCTAssertNotEqual(broadcaster.register(owner: 7, subscriber: 10), 0)
      XCTAssertNotEqual(broadcaster.register(owner: 7, subscriber: 11), 0)
      XCTAssertNotEqual(broadcaster.register(owner: 8, subscriber: 12), 0)
      _ = broadcaster.publishChange(evaluation: evaluation(.serious), evaluatedAt: 100)

      var attempts: [UInt64] = []
      let first = broadcaster.drain(limit: 3) { subscriber, _ in
        attempts.append(subscriber)
        return subscriber == 10 ? .waiting : .delivered
      }
      XCTAssertEqual(first.attempted, 3)
      XCTAssertEqual(first.waiting, 1)
      XCTAssertEqual(first.delivered, 2)
      XCTAssertEqual(first.remaining, 1)
      XCTAssertEqual(attempts, [10, 11, 12])

      attempts.removeAll()
      let retry = broadcaster.drain(limit: 3) { subscriber, _ in
        attempts.append(subscriber)
        return .delivered
      }
      XCTAssertEqual(attempts, [10])
      XCTAssertEqual(retry.delivered, 1)
      XCTAssertEqual(retry.remaining, 0)
    }
  }

  func testGoneChannelsRetireAndOwnerTeardownDropsLiveAndPendingSubscriptions() {
    withThermalBroadcaster(4) { broadcaster in
      let gone = broadcaster.register(owner: 7, subscriber: 10)
      let kept = broadcaster.register(owner: 7, subscriber: 11)
      let otherOwner = broadcaster.register(owner: 8, subscriber: 12)
      XCTAssertNotEqual(gone, 0)
      XCTAssertNotEqual(kept, 0)
      XCTAssertNotEqual(otherOwner, 0)
      _ = broadcaster.publishChange(evaluation: evaluation(.fair), evaluatedAt: 50)

      let batch = broadcaster.drain(limit: 1) { subscriber, _ in
        XCTAssertEqual(subscriber, 10)
        return .gone
      }
      XCTAssertEqual(batch.gone, 1)
      XCTAssertNil(broadcaster.subscription(id: gone))
      XCTAssertEqual(broadcaster.count, 2)
      XCTAssertEqual(broadcaster.pendingCount, 2)

      broadcaster.dropOwner(7)
      XCTAssertNil(broadcaster.subscription(id: kept))
      XCTAssertEqual(broadcaster.count, 1)
      XCTAssertEqual(broadcaster.pendingCount, 1)
      var live: [UInt64] = []
      broadcaster.forEachSubscription { live.append($0.subscriber) }
      XCTAssertEqual(live, [12])
      broadcaster.dropOwner(8)
      XCTAssertEqual(broadcaster.count, 0)
      XCTAssertEqual(broadcaster.pendingCount, 0)
    }
  }

  func testNewSubscriberIsCaughtUpByPowerReadAndDoesNotManufactureAChangeEvent() {
    withThermalBroadcaster(2) { broadcaster in
      _ = broadcaster.publishChange(evaluation: evaluation(.serious), evaluatedAt: 90)
      let id = broadcaster.register(owner: 7, subscriber: 10)
      XCTAssertNotEqual(id, 0)
      XCTAssertEqual(broadcaster.pendingCount, 0)
      XCTAssertEqual(broadcaster.subscription(id: id)?.seenSequence, broadcaster.sequence)
      let batch = broadcaster.drain(limit: 1) { _, _ in
        XCTFail("a new subscriber must not be sent the pre-registration state as a change")
        return .delivered
      }
      XCTAssertEqual(batch.attempted, 0)
    }
  }

  func testIncompleteEvaluationPublishesCriticalEvenWhenComposedBandIsCooler() {
    withThermalBroadcaster(1) { broadcaster in
      XCTAssertNotEqual(broadcaster.register(owner: 7, subscriber: 10), 0)
      let publication = broadcaster.publishChange(
        evaluation: evaluation(.nominal, complete: false), evaluatedAt: 20)
      XCTAssertTrue(publication.changed)
      XCTAssertEqual(broadcaster.currentNotice?.band, .critical)
      XCTAssertEqual(broadcaster.currentNotice?.level, 3)
      XCTAssertEqual(broadcaster.currentNotice?.complete, false)
    }
  }
}
