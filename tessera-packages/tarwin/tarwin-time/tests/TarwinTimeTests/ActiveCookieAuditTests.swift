import TarwinTime
import Testing
import XCTest

@Test func activeCookieAuditUsesTheLiveHeapPrefixAcrossInteriorRemoval() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  var slots = Array(repeating: TimerSlot(), count: 4)
  slots.withUnsafeMutableBufferPointer { storage in
    guard var queue = OneShotTimers(storage: storage, identity: 91, domain: .boot, wakesSystem: false)
    else { Issue.record("queue refused"); return }
    func cookies() -> [UInt64] {
      var ids: [UInt64] = []
      queue.forEachActiveCookie { ids.append($0) }
      return ids.sorted()
    }
    guard let first = queue.arm(deadline: 100, at: now, tolerance: .strict, cookie: 11),
      let second = queue.arm(deadline: 200, at: now, tolerance: .strict, cookie: 22),
      let third = queue.arm(deadline: 300, at: now, tolerance: .strict, cookie: 33),
      let fourth = queue.arm(deadline: 400, at: now, tolerance: .strict, cookie: 44)
    else { Issue.record("arm refused"); return }
    #expect(cookies() == [11, 22, 33, 44])
    // Remove neither the heap root nor the last backing slot. The audit
    // still has to come from the active heap prefix, never from storage order.
    let cancelledThird = queue.cancel(third)
    #expect(cancelledThird)
    #expect(cookies() == [11, 22, 44])
    let cancelledFirst = queue.cancel(first)
    #expect(cancelledFirst)
    #expect(cookies() == [22, 44])
    let cancelledFourth = queue.cancel(fourth)
    #expect(cancelledFourth)
    #expect(cookies() == [22])
    let cancelledSecond = queue.cancel(second)
    #expect(cancelledSecond)
    #expect(cookies() == [])
  }
}

@Test func activeCookieAuditMatchesLiveKeysAcrossRandomReuse() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  var slots = Array(repeating: TimerSlot(), count: 8)
  slots.withUnsafeMutableBufferPointer { storage in
    guard var queue = OneShotTimers(storage: storage, identity: 93, domain: .boot, wakesSystem: false)
    else { Issue.record("queue refused"); return }
    var live: [(key: TimerKey, cookie: UInt64)] = []
    var random = UInt64(0x243f_6a88_85a3_08d3)
    func nextRandom() -> UInt64 {
      random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return random >> 11
    }
    for operation in 0..<256 {
      if live.isEmpty || nextRandom() % 3 != 0 {
        let cookie = UInt64(operation + 1)
        if let key = queue.arm(
          deadline: 1_000 + nextRandom() % 20_000,
          at: now, tolerance: .strict, cookie: cookie)
        {
          live.append((key, cookie))
        }
      } else {
        let at = Int(nextRandom() % UInt64(live.count))
        let removed = live.remove(at: at)
        let cancelled = queue.cancel(removed.key)
        #expect(cancelled)
      }
      var audited: [UInt64] = []
      queue.forEachActiveCookie { audited.append($0) }
      #expect(audited.sorted() == live.map(\.cookie).sorted())
    }
  }
}

final class ActiveCookieAuditPerformanceTests: XCTestCase {
  /// Active-cookie audit at the section-32 timer capacity is proportional to
  /// live timers, not empty backing slots. Sixteen timers occupy a 65,536-slot
  /// queue; every iteration audits them all after a cancel/rearm pair that
  /// permutes the indexed heaps.
  func testSparseActiveCookieAuditBenchmarkAtTimerCapacity() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 65_536)
    slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = OneShotTimers(
        storage: storage, identity: 92, domain: .boot, wakesSystem: false)
      else { XCTFail("queue refused"); return }
      var keys: [TimerKey] = []
      for i in 0..<16 {
        guard let key = queue.arm(
          deadline: 1_000_000_000 + UInt64(i) * 991,
          at: now, tolerance: .strict, cookie: UInt64(i + 1))
        else { XCTFail("arm refused"); return }
        keys.append(key)
      }
      var generation = UInt64(0)
      measure {
        for _ in 0..<1_024 {
          var seen = 0
          queue.forEachActiveCookie { _ in seen += 1 }
          XCTAssertEqual(seen, 16)
          XCTAssertTrue(queue.cancel(keys[0]))
          generation &+= 1
          guard let key = queue.arm(
            deadline: 1_000_000_000 + generation * 991,
            at: now, tolerance: .strict, cookie: 1)
          else { XCTFail("rearm refused"); return }
          keys[0] = key
        }
      }
      XCTAssertEqual(queue.count, 16)
    }
  }
}
