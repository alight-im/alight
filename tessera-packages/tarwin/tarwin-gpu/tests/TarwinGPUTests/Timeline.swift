import XCTest

@testable import TarwinGPU

final class TimelineTests: XCTestCase {
  func testSignalPublishesBeforeWakeAndDropsDonation() {
    withUnsafeTemporaryAllocation(of: FenceWait.self, capacity: 2) { storage in
      storage.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
      defer { storage.deinitialize() }
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 2) { priorities in
        priorities.initialize(repeating: 0)
        defer { priorities.deinitialize() }
        withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 4) { index in
          index.initialize(repeating: FenceWaitIndex())
          defer { index.deinitialize() }
          var t = GpuTimeline(storage: storage, priorities: priorities, index: index)!
      var boost: UInt32 = 0
      var visible: UInt64 = 0
      var woke: UInt64 = 0
      let donate: (UInt32) -> Void = { p in boost = p }
      let publish: (UInt64) -> Void = { v in visible = v }
      let wake: (UInt64) -> Void = { key in if visible >= 3 { woke = key } }
      XCTAssertTrue(
        t.waitFor(false, FenceWait(key: 5, target: 3, priority: 5), donate) == WaitResult.denied)
      XCTAssertTrue(
        t.waitFor(true, FenceWait(key: 5, target: 3, priority: 5), donate) == WaitResult.queued)
      XCTAssertTrue(
        t.waitFor(true, FenceWait(key: 7, target: 9, priority: 1), donate) == WaitResult.queued)
      XCTAssertTrue(boost == 5)
      XCTAssertTrue(!t.advance(false, 3, publish, wake, donate))
      XCTAssertTrue(t.advance(true, 3, publish, wake, donate))
      XCTAssertTrue(woke == 5 && boost == 1 && t.count == 1)
      XCTAssertTrue(!t.advance(true, 1, publish, wake, donate))
      XCTAssertTrue(t.cancel(7, donate))
          XCTAssertTrue(boost == 0 && visible == 3)
        }
      }
    }
  }

  func testInitialValueIsAlreadyReachedAndSignalsCannotRegressBelowIt() {
    withUnsafeTemporaryAllocation(of: FenceWait.self, capacity: 1) { storage in
      storage.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
      defer { storage.deinitialize() }
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 1) { priorities in
        priorities.initialize(repeating: 0)
        defer { priorities.deinitialize() }
        withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 2) { index in
          index.initialize(repeating: FenceWaitIndex())
          defer { index.deinitialize() }
          guard var t = GpuTimeline(
            storage: storage, priorities: priorities, index: index, initialValue: 41)
          else {
            XCTFail("valid initial-value timeline rejected")
            return
          }
          let donate: (UInt32) -> Void = { _ in }
          let publish: (UInt64) -> Void = { _ in }
          var woken: UInt64 = 0
          let wake: (UInt64) -> Void = { woken = $0 }
          XCTAssertEqual(t.value, 41)
          XCTAssertEqual(
            t.waitFor(true, FenceWait(key: 7, target: 41, priority: 3), donate), .ready)
          XCTAssertEqual(
            t.waitFor(true, FenceWait(key: 7, target: 42, priority: 3), donate), .queued)
          XCTAssertFalse(t.advance(true, 40, publish, wake, donate))
          XCTAssertTrue(t.advance(true, 42, publish, wake, donate))
          XCTAssertEqual(woken, 7)
        }
      }
    }
  }

  func testHeapWakesInTargetOrderAndExactCancellationSurvivesChurn() {
    withUnsafeTemporaryAllocation(of: FenceWait.self, capacity: 64) { storage in
      storage.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
      defer { storage.deinitialize() }
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 64) { priorities in
        priorities.initialize(repeating: 0)
        defer { priorities.deinitialize() }
        withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 128) { index in
          index.initialize(repeating: FenceWaitIndex())
          defer { index.deinitialize() }
          var t = GpuTimeline(storage: storage, priorities: priorities, index: index)!
        var boost: UInt32 = 0
        let donate: (UInt32) -> Void = { boost = $0 }
        var targets: [UInt64: UInt64] = [:]
        var livePriority: [UInt64: UInt32] = [:]
        for key in 1...64 {
          let target = UInt64((key * 37) % 101)
          let priority = UInt32((key * 19) % 23)
          targets[UInt64(key)] = target
          livePriority[UInt64(key)] = priority
          XCTAssertEqual(
            t.waitFor(
              true, FenceWait(key: UInt64(key), target: target, priority: priority), donate),
            .queued)
          XCTAssertEqual(t.inheritedPriority(), livePriority.values.max())
          XCTAssertEqual(boost, livePriority.values.max())
        }
        XCTAssertEqual(
          t.waitFor(true, FenceWait(key: 1, target: 200, priority: 1), donate), .duplicate)
        XCTAssertEqual(
          t.waitFor(true, FenceWait(key: 65, target: 200, priority: 1), donate), .full)

        for key in stride(from: 3, through: 63, by: 6) {
          XCTAssertTrue(t.cancel(UInt64(key), donate))
          XCTAssertFalse(t.cancel(UInt64(key), donate))
          targets.removeValue(forKey: UInt64(key))
          livePriority.removeValue(forKey: UInt64(key))
          XCTAssertEqual(t.inheritedPriority(), livePriority.values.max())
          let priority = UInt32(30 + key)
          XCTAssertEqual(
            t.waitFor(
              true,
              FenceWait(key: UInt64(key), target: 150 + UInt64(key), priority: priority),
              donate), .queued)
          targets[UInt64(key)] = 150 + UInt64(key)
          livePriority[UInt64(key)] = priority
          XCTAssertEqual(t.inheritedPriority(), livePriority.values.max())
        }

        var woken: [UInt64] = []
        let publish: (UInt64) -> Void = { _ in }
        let wake: (UInt64) -> Void = { woken.append($0) }
        XCTAssertTrue(t.advance(true, 100, publish, wake, donate))
        var previous: UInt64 = 0
        for key in woken {
          livePriority.removeValue(forKey: key)
          let target = targets.removeValue(forKey: key)
          XCTAssertNotNil(target)
          XCTAssertLessThanOrEqual(target ?? .max, 100)
          XCTAssertGreaterThanOrEqual(target ?? 0, previous)
          previous = target ?? 0
        }
        XCTAssertEqual(t.count, targets.count)
        XCTAssertEqual(t.inheritedPriority(), livePriority.values.max())
        XCTAssertEqual(boost, livePriority.values.max())

        let firstWave = woken.count
        let remaining = t.count
        XCTAssertTrue(t.advance(true, .max, publish, wake, donate))
        XCTAssertEqual(t.count, 0)
        XCTAssertEqual(t.inheritedPriority(), 0)
        XCTAssertEqual(boost, 0)
        XCTAssertEqual(woken.count, firstWave + remaining)
        XCTAssertEqual(Set(woken), Set((1...64).map { UInt64($0) }))
      }
    }
  }
  }

  func testRandomizedChurnMatchesReferenceTimeline() {
    withUnsafeTemporaryAllocation(of: FenceWait.self, capacity: 32) { storage in
      storage.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
      defer { storage.deinitialize() }
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 32) { priorities in
        priorities.initialize(repeating: 0)
        defer { priorities.deinitialize() }
        withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 64) { index in
          index.initialize(repeating: FenceWaitIndex())
          defer { index.deinitialize() }
          var t = GpuTimeline(storage: storage, priorities: priorities, index: index)!
          var live: [UInt64: (target: UInt64, priority: UInt32)] = [:]
          var nextKey: UInt64 = 1
          var random: UInt64 = 0x853c_49e6_748f_ea9b
          let donate: (UInt32) -> Void = { _ in }
          let publish: (UInt64) -> Void = { _ in }

          func draw() -> UInt64 {
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return random >> 11
          }
          func checkPriority() {
            XCTAssertEqual(t.inheritedPriority(), live.values.map(\.priority).max() ?? 0)
          }

          for step in 0..<500 {
            let choice = Int(draw() % 5)
            if (choice == 0 || choice == 1) && live.count < 32 {
              let key = nextKey
              nextKey += 1
              let target = t.value + 1 + draw() % 200
              let priority = UInt32(draw() % 100)
              XCTAssertEqual(
                t.waitFor(true, FenceWait(key: key, target: target, priority: priority), donate),
                .queued, "insert step \(step)")
              live[key] = (target, priority)
            } else if choice == 2 && !live.isEmpty {
              let keys = live.keys.sorted()
              let key = keys[Int(draw() % UInt64(keys.count))]
              XCTAssertTrue(t.cancel(key, donate), "cancel step \(step)")
              live.removeValue(forKey: key)
            } else {
              let target = t.value + draw() % 120
              let expected = live.filter { $0.value.target <= target && $0.value.target > t.value }
                .sorted {
                  if $0.value.target != $1.value.target {
                    return $0.value.target < $1.value.target
                  }
                  return $0.key < $1.key
                }.map(\.key)
              var woken: [UInt64] = []
              XCTAssertTrue(
                t.advance(true, target, publish, { woken.append($0) }, donate),
                "advance step \(step)")
              XCTAssertEqual(woken, expected, "wake order step \(step)")
              for key in woken { live.removeValue(forKey: key) }
            }
            XCTAssertEqual(t.count, live.count, "count step \(step)")
            checkPriority()
          }
        }
      }
    }
  }

  func testTimelineRejectsUnscalableOrDirtyIndexStorage() {
    withUnsafeTemporaryAllocation(of: FenceWait.self, capacity: 2) { storage in
      storage.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
      defer { storage.deinitialize() }
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 2) { priorities in
        priorities.initialize(repeating: 0)
        defer { priorities.deinitialize() }
        withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 4) { index in
          index.initialize(repeating: FenceWaitIndex())
          defer { index.deinitialize() }
          index[1].state = 1
          XCTAssertTrue(GpuTimeline(storage: storage, priorities: priorities, index: index) == nil)
          index[1] = FenceWaitIndex()
        }
        withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 3) { small in
          small.initialize(repeating: FenceWaitIndex())
          defer { small.deinitialize() }
          XCTAssertTrue(GpuTimeline(storage: storage, priorities: priorities, index: small) == nil)
        }
      }
    }
  }

  func testDoorbellRefusesNonPageRangesAndRevokedSlots() {
    let ok: (UInt64, UInt64, UInt64, UInt64) -> Bool = { p, o, b, e in
      return p == 2 && o == 16384 && b == 16384 && e == 7
    }
    let offsets = [UInt64(16384)]
    offsets.withUnsafeBufferPointer { storage in
      guard let designated = DoorbellPageSet(
        storage: storage, apertureBytes: 32768, pageBytes: 16384)
      else {
        XCTFail("valid doorbell set rejected")
        return
      }
      let g = DoorbellGrant(process: 2, page: 16384, slotEpoch: 7)
      let enforced = DoorbellEnforcement.deviceModel
      XCTAssertTrue(grantDoorbell(designated, g, 7, enforcement: enforced, ok))
      XCTAssertTrue(!grantDoorbell(designated, g, 8, enforcement: enforced, ok))
      XCTAssertTrue(!grantDoorbell(designated, g, 0, enforcement: enforced, ok))
      XCTAssertTrue(!grantDoorbell(
        designated, DoorbellGrant(process: 0, page: 16384, slotEpoch: 7), 7,
        enforcement: enforced, ok))
      XCTAssertTrue(!grantDoorbell(
        designated, DoorbellGrant(process: 2, page: 0, slotEpoch: 7), 7,
        enforcement: enforced, ok))
    }
    for invalid in [[UInt64(0), 8192], [8192, 8192], [32768], [16384, 8192]] {
      invalid.withUnsafeBufferPointer { storage in
        if case .some = DoorbellPageSet(storage: storage, apertureBytes: 32768, pageBytes: 16384) {
          XCTFail("invalid doorbell set accepted")
        }
      }
    }
  }
}
