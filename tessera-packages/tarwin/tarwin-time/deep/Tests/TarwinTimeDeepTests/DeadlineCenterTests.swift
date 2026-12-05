import TarwinTime
import TarwinTimeDeep
import XCTest

final class DeepDeadlineCenterTests: XCTestCase {
  func testPublishesTheEarliestWindowAcrossBothClocks() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 8)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 11) else {
        XCTFail("center refused")
        return
      }
      let monotonic = try XCTUnwrap(center.register(token: 1, domain: .monotonic))
      let boot = try XCTUnwrap(center.register(token: 2, domain: .boot))
      XCTAssertTrue(center.publish(monotonic, windowEnd: 1_000))
      XCTAssertTrue(center.publish(boot, windowEnd: 800))

      let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
      var next = try XCTUnwrap(center.next(at: now))
      XCTAssertEqual(next.domain, .boot)
      XCTAssertEqual(next.windowEnd, 800)
      XCTAssertEqual(next.boot, 800)
      XCTAssertFalse(next.due)

      XCTAssertTrue(center.publish(monotonic, windowEnd: 500))
      next = try XCTUnwrap(center.next(at: now))
      XCTAssertEqual(next.domain, .monotonic)
      XCTAssertEqual(next.windowEnd, 500)
      XCTAssertEqual(next.boot, 500)

      XCTAssertTrue(center.publish(monotonic, windowEnd: nil))
      next = try XCTUnwrap(center.next(at: now))
      XCTAssertEqual(next.domain, .boot)
      XCTAssertEqual(next.boot, 800)

      XCTAssertTrue(center.publish(boot, windowEnd: nil))
      XCTAssertNil(center.next(at: now))
    }
  }

  func testMonotonicWindowsConvertThroughTheCurrentSleepOffset() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 12) else {
        XCTFail("center refused")
        return
      }
      let key = try XCTUnwrap(center.register(token: 9, domain: .monotonic))
      XCTAssertTrue(center.publish(key, windowEnd: 150))
      let awake = SystemTime(monotonic: 100, boot: 1_000, utc: nil)
      let next = try XCTUnwrap(center.next(at: awake))
      XCTAssertEqual(next.boot, 1_050)
      XCTAssertFalse(next.due)

      let later = SystemTime(monotonic: 150, boot: 1_050, utc: nil)
      XCTAssertTrue(try XCTUnwrap(center.next(at: later)).due)
    }
  }

  func testReusedSlotRejectsTheStaleKey() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 13) else {
        XCTFail("center refused")
        return
      }
      let stale = try XCTUnwrap(center.register(token: 1, domain: .monotonic))
      XCTAssertTrue(center.publish(stale, windowEnd: 100))
      XCTAssertTrue(center.unregister(stale))
      XCTAssertFalse(center.publish(stale, windowEnd: 200))
      XCTAssertNil(center.nextWindowEnd(.monotonic))

      let fresh = try XCTUnwrap(center.register(token: 2, domain: .monotonic))
      XCTAssertTrue(center.publish(fresh, windowEnd: 200))
      XCTAssertFalse(center.publish(stale, windowEnd: 300))
      XCTAssertEqual(center.nextWindowEnd(.monotonic), 200)
    }
  }

  func testEveryRegisteredSourceIsWithdrawnInOrderAfterUpdates() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 64)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 14) else {
        XCTFail("center refused")
        return
      }
      var keys: [DeepDeadlineKey] = []
      for i in 0..<64 {
        let key = try XCTUnwrap(
          center.register(token: UInt64(i + 1), domain: i % 2 == 0 ? .monotonic : .boot))
        XCTAssertTrue(center.publish(key, windowEnd: 10_000 - UInt64(i) * 100))
        keys.append(key)
      }
      XCTAssertEqual(center.nextWindowEnd(.monotonic), 10_000 - 62 * 100)
      XCTAssertEqual(center.nextWindowEnd(.boot), 10_000 - 63 * 100)

      // Move a middle source ahead of every existing window and then behind
      // them; both directions must repair its heap rather than append a copy.
      XCTAssertTrue(center.publish(keys[20], windowEnd: 10))
      XCTAssertEqual(center.nextWindowEnd(.monotonic), 10)
      XCTAssertTrue(center.publish(keys[20], windowEnd: 20_000))
      XCTAssertEqual(center.nextWindowEnd(.monotonic), 10_000 - 62 * 100)

      for key in keys.reversed() { XCTAssertTrue(center.unregister(key)) }
      XCTAssertEqual(center.count, 0)
      XCTAssertNil(center.nextWindowEnd(.monotonic))
      XCTAssertNil(center.nextWindowEnd(.boot))
    }
  }

  func testUnavailablePublicationsAreCountedAndRemovedExactlyOnce() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 17) else {
        XCTFail("center refused")
        return
      }
      let key = try XCTUnwrap(center.register(token: 3, domain: .monotonic))
      XCTAssertTrue(center.publish(key, windowEnd: 100))
      XCTAssertTrue(center.publish(key, publication: .unavailable))
      XCTAssertNil(center.nextWindowEnd(.monotonic))
      XCTAssertEqual(center.unavailableCount, 1)
      XCTAssertTrue(center.hasUnavailable)

      XCTAssertTrue(center.publish(key, publication: .unavailable))
      XCTAssertEqual(center.unavailableCount, 1)
      XCTAssertTrue(center.publish(key, publication: .windowEnd(200)))
      XCTAssertEqual(center.unavailableCount, 0)
      XCTAssertEqual(center.nextWindowEnd(.monotonic), 200)

      XCTAssertTrue(center.publish(key, publication: .unavailable))
      XCTAssertTrue(center.unregister(key))
      XCTAssertEqual(center.unavailableCount, 0)
      XCTAssertFalse(center.hasUnavailable)
    }
  }

  /// Deterministic publication churn checked against a model. This exercises
  /// both indexed heaps through insertion, movement, removal, slot reuse and
  /// uncertainty transitions; it must never depend on iteration order.
  func testRandomizedPublicationChurnMatchesAModel() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 24)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 18) else {
        XCTFail("center refused")
        return
      }
      struct Entry {
        var key: DeepDeadlineKey?
        var domain: DeepDeadlineDomain
        var end: UInt64?
        var unavailable: Bool
      }
      var entries = Array(
        repeating: Entry(key: nil, domain: .monotonic, end: nil, unavailable: false), count: 24)
      var state = UInt64(0x9e37_79b9_7f4a_7c15)
      func random() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
      }

      for _ in 0..<2_000 {
        let slot = Int(random() % 24)
        if entries[slot].key == nil {
          let domain: DeepDeadlineDomain = random() & 1 == 0 ? .monotonic : .boot
          entries[slot].key = try XCTUnwrap(center.register(token: UInt64(slot + 1), domain: domain))
          entries[slot].domain = domain
          entries[slot].end = nil
          entries[slot].unavailable = false
        } else {
          let key = entries[slot].key!
          switch random() % 5 {
          case 0, 1:
            let end = random() % 1_000_000
            XCTAssertTrue(center.publish(key, publication: .windowEnd(end)))
            entries[slot].end = end
            entries[slot].unavailable = false
          case 2:
            XCTAssertTrue(center.publish(key, publication: .none))
            entries[slot].end = nil
            entries[slot].unavailable = false
          case 3:
            XCTAssertTrue(center.publish(key, publication: .unavailable))
            entries[slot].end = nil
            entries[slot].unavailable = true
          default:
            XCTAssertTrue(center.unregister(key))
            entries[slot].key = nil
            entries[slot].end = nil
            entries[slot].unavailable = false
          }
        }

        for domain in [DeepDeadlineDomain.monotonic, .boot] {
          let expected = entries.compactMap { entry in
            entry.key != nil && entry.domain == domain ? entry.end : nil
          }.min()
          XCTAssertEqual(center.nextWindowEnd(domain), expected)
        }
        XCTAssertEqual(
          center.unavailableCount,
          entries.reduce(0) { $0 + ($1.key != nil && $1.unavailable ? 1 : 0) })
        XCTAssertEqual(center.count, entries.reduce(0) { $0 + ($1.key != nil ? 1 : 0) })
      }
    }
  }

  /// Steady-state publication churn with every source slot occupied. The
  /// operation measured is the indexed heap repair that runs on each timer
  /// subsystem's deadline-changed interrupt path; it must not scan slots.
  func testFullCenterPublishBenchmark() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 1_024)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 15) else {
        XCTFail("center refused")
        return
      }
      var keys: [DeepDeadlineKey] = []
      for i in 0..<1_024 {
        let key = try XCTUnwrap(
          center.register(token: UInt64(i + 1), domain: i % 2 == 0 ? .monotonic : .boot))
        XCTAssertTrue(center.publish(key, windowEnd: 1_000_000 + UInt64(i) * 37))
        keys.append(key)
      }
      var generation = UInt64(0)
      withUnsafeMutablePointer(to: &center) { centerPointer in
        measure {
          for i in 0..<1_024 {
            generation &+= 1
            XCTAssertTrue(centerPointer.pointee.publish(
              keys[i], windowEnd: 1_000_000 + generation * 31 + UInt64((i * 19) % 97)))
          }
        }
      }
      XCTAssertEqual(center.count, 1_024)
    }
  }

  /// The tickless fast path is a constant-time pair of heap-root reads plus
  /// one conversion, even with every source slot occupied.
  func testFullCenterNextBenchmark() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 1_024)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = DeepDeadlineCenter(storage: storage, identity: 16) else {
        XCTFail("center refused")
        return
      }
      for i in 0..<1_024 {
        let key = try XCTUnwrap(
          center.register(token: UInt64(i + 1), domain: i % 2 == 0 ? .monotonic : .boot))
        XCTAssertTrue(center.publish(key, windowEnd: 1_000_000 + UInt64(i) * 37))
      }
      let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
      var observed = UInt64(0)
      withUnsafeMutablePointer(to: &center) { centerPointer in
        measure {
          for _ in 0..<1_024 {
            observed &+= centerPointer.pointee.next(at: now)?.boot ?? 0
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
    }
  }
}
