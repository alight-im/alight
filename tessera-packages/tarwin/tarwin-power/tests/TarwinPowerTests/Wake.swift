import XCTest

@testable import TarwinPower

func withWakeLocks<Result>(
  _ capacity: Int, _ body: (inout WakeLocks) throws -> Result
) rethrows -> Result {
  var slots = [WakeLockSlot](repeating: WakeLockSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var buckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { buffer in
    try buckets.withUnsafeMutableBufferPointer { bucketBuffer in
      var locks = WakeLocks(slots: buffer, deviceBuckets: bucketBuffer)!
      return try body(&locks)
    }
  }
}

func withWakeSources<Result>(
  _ capacity: Int, _ body: (inout WakeSourceRegistry) throws -> Result
) rethrows -> Result {
  var slots = [WakeSourceSlot](repeating: WakeSourceSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var ownerBuckets = [Int](repeating: -1, count: bucketCount)
  let deviceBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: bucketCount)
  deviceBuckets.initialize(repeating: -1)
  defer { deviceBuckets.deallocate() }
  return try slots.withUnsafeMutableBufferPointer { buffer in
    try ownerBuckets.withUnsafeMutableBufferPointer { ownerBuffer in
      var registry = WakeSourceRegistry(
        slots: buffer, ownerBuckets: ownerBuffer, deviceBuckets: deviceBuckets)!
      return try body(&registry)
    }
  }
}

final class WakeTests: XCTestCase {
  func testLocksAreAttributedAndFinalCloseFollowsObjectLifetime() {
    withWakeLocks(2) { locks in
    XCTAssertTrue(locks.acquire(10, .system, false, kind: .cpu, deadline: 100) == 0)
    let device = locks.acquire(10, .device(9), true, kind: .network, deadline: nil)
    XCTAssertTrue(device != 0 && locks.preventsSleep(.device(9)))
    XCTAssertTrue(!locks.preventsSleep(.system))
    XCTAssertTrue(!locks.preventsSleep(.device(8)))
    XCTAssertEqual(locks.holder(id: device)?.process, 10)
    // A transferred handle's final close is object destruction even when the
    // closing process is not the acquisition's audit attribution. The object
    // layer owns transfer/reference authority; this table must not refuse it.
    XCTAssertTrue(locks.release(device))
    XCTAssertNil(locks.holder(id: device))
    let replacement = locks.acquire(10, .device(9), true, kind: .network, deadline: nil)
    XCTAssertNotEqual(replacement, 0)
    let system = locks.acquire(11, .system, true, kind: .cpu, deadline: 100)
    XCTAssertTrue(system != 0 && locks.preventsSleep(.device(8)))
    XCTAssertTrue(locks.acquire(12, .system, true, kind: .cpu, deadline: 100) == 0)
    var attributed: [WakeHolder] = []
    locks.forEachHolder { attributed.append($0) }
    XCTAssertEqual(
      attributed,
      [
        WakeHolder(process: 10, id: replacement, scope: .device(9), kind: .network, deadline: nil),
        WakeHolder(process: 11, id: system, scope: .system, kind: .cpu, deadline: 100),
      ])
    XCTAssertTrue(locks.release(replacement))
    XCTAssertTrue(locks.release(system))
    XCTAssertTrue(!locks.preventsSleep(.system))
    }
  }

  func testCPULocksAreFiniteAndExpiryAndRevocationAreAttributed() throws {
    try withWakeLocks(3) { locks in
    XCTAssertEqual(locks.acquire(10, .system, true, kind: .cpu, deadline: nil), 0)
    XCTAssertEqual(locks.acquire(10, .system, true, kind: .display, deadline: 0), 0)
    let display = locks.acquire(10, .device(4), true, kind: .display, deadline: 20)
    let cpu = locks.acquire(11, .system, true, kind: .cpu, deadline: 30)
    let auditReason = try XCTUnwrap(WakeLockReason(Array("network transfer".utf8)))
    XCTAssertNil(WakeLockReason([UInt8](repeating: 0, count: WakeLockReason.maximumBytes + 1)))
    let network = locks.acquire(
      12, .device(8), true, kind: .network, reason: auditReason, deadline: nil)
    XCTAssertNotEqual(display, 0)
    XCTAssertNotEqual(cpu, 0)
    XCTAssertNotEqual(network, 0)
    XCTAssertEqual(locks.holder(id: network)?.reason, auditReason)
    var reasonCopy = [UInt8](repeating: 0, count: WakeLockReason.maximumBytes)
    let reasonLength = reasonCopy.withUnsafeMutableBufferPointer {
      locks.holder(id: network)?.reason.copyBytes(into: $0)
    }
    XCTAssertEqual(reasonLength, auditReason.count)
    XCTAssertEqual(Array(reasonCopy.prefix(auditReason.count)), Array("network transfer".utf8))
    var expired19: [WakeHolder] = []
    locks.expire(now: 19) { expired19.append($0) }
    XCTAssertEqual(expired19, [])
    XCTAssertTrue(locks.preventsSleep(.system))
    var expired20: [WakeHolder] = []
    locks.expire(now: 20) { expired20.append($0) }
    XCTAssertEqual(
      expired20,
      [WakeHolder(process: 10, id: display, scope: .device(4), kind: .display, deadline: 20)])

    // Expiry ends the power assertion atomically, but the WakeLock object
    // survives as terminal object state until its last handle closes. That is
    // what makes PEER_CLOSED/Object.info meaningful for an existing handle.
    XCTAssertEqual(locks.state(id: display), .expired)
    XCTAssertNotNil(locks.holder(id: display))
    // The still-active system-scoped CPU lock holds every subsystem awake;
    // the display lock's own scope index has nevertheless been removed.
    XCTAssertTrue(locks.preventsSleep(.device(4)))
    XCTAssertEqual(locks.activeCount, 2)
    XCTAssertEqual(locks.count, 3)
    // Final close of a terminal object recycles it without deactivating its
    // power indexes a second time.
    XCTAssertTrue(locks.release(display))
    XCTAssertNil(locks.holder(id: display))
    XCTAssertEqual(locks.activeCount, 2)
    XCTAssertEqual(locks.count, 2)

    XCTAssertEqual(
      locks.revoke(cpu),
      WakeHolder(process: 11, id: cpu, scope: .system, kind: .cpu, deadline: 30))
    XCTAssertEqual(locks.state(id: cpu), .revoked)
    XCTAssertNotNil(locks.holder(id: cpu))
    XCTAssertFalse(locks.preventsSleep(.device(4)))
    XCTAssertNil(locks.revoke(cpu))
    var activeWithTerminalObjects: [WakeHolder] = []
    locks.forEachHolder { activeWithTerminalObjects.append($0) }
    XCTAssertEqual(activeWithTerminalObjects.map(\.id), [network])
    XCTAssertTrue(locks.release(cpu))
    XCTAssertNil(locks.holder(id: cpu))
    var remaining: [WakeHolder] = []
    locks.forEachHolder { remaining.append($0) }
    XCTAssertEqual(
      remaining,
      [WakeHolder(
        process: 12, id: network, scope: .device(8), kind: .network,
        reason: auditReason, deadline: nil)])
    XCTAssertEqual(locks.holder(id: network)?.process, 12)
    XCTAssertEqual(locks.activeCount, 1)
    XCTAssertEqual(locks.count, 1)
    }
  }

  func testDeviceScopeIndexStaysExactAcrossBucketChainsAndReleases() {
    withWakeLocks(64) { locks in
      var ids: [UInt64] = []
      for device in 0..<32 {
        let id = locks.acquire(
          UInt64(device + 1), .device(UInt64(device)), true, kind: .network, deadline: nil)
        XCTAssertNotEqual(id, 0)
        ids.append(id)
      }
      for device in 0..<32 {
        XCTAssertTrue(locks.preventsSleep(.device(UInt64(device))))
        XCTAssertFalse(locks.preventsSleep(.device(UInt64(device + 32))))
      }
      for device in stride(from: 0, to: 32, by: 3) {
        XCTAssertTrue(locks.release(ids[device]))
      }
      for device in 0..<32 {
        XCTAssertEqual(locks.preventsSleep(.device(UInt64(device))), device % 3 != 0)
      }
    }
  }

  func testFixedSlotsRecycleGenerationsAndRejectStaleHandles() {
    withWakeLocks(4) { locks in
      var first: [UInt64] = []
      for process in 1...4 {
        let id = locks.acquire(UInt64(process), .system, true, kind: .cpu, deadline: 100)
        XCTAssertNotEqual(id, 0)
        first.append(id)
      }
      XCTAssertEqual(locks.acquire(9, .system, true, kind: .cpu, deadline: 100), 0)
      for id in first { XCTAssertTrue(locks.release(id)) }
      for _ in 0..<1_000 {
        let id = locks.acquire(7, .system, true, kind: .cpu, deadline: 100)
        XCTAssertNotEqual(id, 0)
        XCTAssertTrue(locks.release(id))
      }
      var recycled: [UInt64] = []
      for _ in 0..<4 {
        let id = locks.acquire(8, .system, true, kind: .cpu, deadline: 100)
        XCTAssertNotEqual(id, 0)
        recycled.append(id)
      }
      XCTAssertEqual(locks.acquire(9, .system, true, kind: .cpu, deadline: 100), 0)
      for id in recycled { XCTAssertTrue(locks.release(id)) }
      for process in 1...4 {
        XCTAssertFalse(locks.release(first[process - 1]))
        XCTAssertNil(locks.holder(id: first[process - 1]))
      }
    }
  }

  func testExpiryHeapRemainsOrderedAcrossInterleavedReleases() {
    withWakeLocks(32) { locks in
      var live: [UInt64: UInt64] = [:]
      for step in 0..<240 {
        let deadline = UInt64((step * 37 + 11) % 101 + 1)
        if step % 5 == 4, let victim = live.keys.sorted().first {
          XCTAssertTrue(locks.release(victim))
          live.removeValue(forKey: victim)
        } else {
          let id = locks.acquire(7, .system, true, kind: .cpu, deadline: deadline)
          XCTAssertNotEqual(id, 0)
          live[id] = deadline
        }
        XCTAssertEqual(locks.nextExpiry, live.values.min())
        XCTAssertEqual(locks.preventsSystemSleep(), !live.isEmpty)
        if step % 17 == 16 {
          let now: UInt64 = step % 2 == 0 ? 50 : 101
          var previous: UInt64 = 0
          var first = true
          var expired: [WakeHolder] = []
          locks.expire(now: now) { holder in
            XCTAssertLessThanOrEqual(holder.deadline ?? .max, now)
            XCTAssertTrue(first || holder.deadline! >= previous)
            first = false
            previous = holder.deadline!
            live.removeValue(forKey: holder.id)
            expired.append(holder)
          }
          // The test closes the terminal objects immediately, as the object
          // layer does after the last expired handle closes. Until that close
          // they remain object storage and are not recycled.
          for holder in expired {
            XCTAssertEqual(locks.state(id: holder.id), .expired)
            XCTAssertTrue(locks.release(holder.id))
          }
          XCTAssertEqual(locks.nextExpiry, live.values.min())
        }
      }
      var expired: [WakeHolder] = []
      locks.expire(now: 101) { holder in
        live.removeValue(forKey: holder.id)
        expired.append(holder)
      }
      for holder in expired { XCTAssertTrue(locks.release(holder.id)) }
      XCTAssertTrue(live.isEmpty)
      XCTAssertNil(locks.nextExpiry)
      XCTAssertFalse(locks.preventsSystemSleep())
      XCTAssertEqual(locks.activeCount, 0)
      XCTAssertEqual(locks.count, 0)
    }
  }

  func testWakePatternRequiresSignificantBitsAndEntirePayload() throws {
    let p = try XCTUnwrap(WakePattern(offset: 1, data: [0xa5, 0xbb], mask: [0xf0, 0xff]))
    XCTAssertTrue(p.matches([0, 0xaf, 0xbb]))
    XCTAssertTrue(!p.matches([0, 0xa5]))
    XCTAssertTrue(!p.matches([0, 0xa5, 0xba]))
    XCTAssertNil(WakePattern(offset: 0, data: [0], mask: [0]))
    XCTAssertNil(WakePattern(offset: -1, data: [0], mask: [1]))
    XCTAssertNil(WakePattern(offset: 0, data: [], mask: []))
    XCTAssertNil(WakePattern(offset: 0, data: [1], mask: []))
    XCTAssertNil(
      WakePattern(
        offset: 0, data: [UInt8](repeating: 1, count: 129),
        mask: [UInt8](repeating: 1, count: 129)))
  }
}

final class WakeSourceRegistryTests: XCTestCase {
  func testAttributedWakeSourcesAndPatternValidation() throws {
    try withWakeSources(2) { registry in
    let timer = registry.register(owner: 7, device: 0, kind: .timer, pattern: nil)
    XCTAssertNotEqual(timer, 0)
    XCTAssertEqual(
      registry.activate(id: timer),
      WakeEvent(source: timer, owner: 7, device: 0, cause: .timer))
    XCTAssertNil(registry.activate(id: timer, packet: [0]))

    XCTAssertEqual(
      registry.register(owner: 8, device: 3, kind: .networkPattern, pattern: nil), 0)
    let filter = try XCTUnwrap(WakePattern(offset: 1, data: [0xa0], mask: [0xf0]))
    let network = registry.register(
      owner: 8, device: 3, kind: .networkPattern, pattern: filter)
    XCTAssertNotEqual(network, 0)
    XCTAssertEqual(registry.register(owner: 9, device: 4, kind: .interrupt, pattern: nil), 0)
    XCTAssertEqual(registry.count, 2)
    var armed: [UInt64] = []
    registry.forEachSource { if $0.enabled { armed.append($0.id) } }
    XCTAssertEqual(armed, [timer, network])
    XCTAssertEqual(registry.source(id: network)?.pattern, filter)
    XCTAssertNil(registry.activate(id: network, packet: [0, 0xb0]))
    XCTAssertEqual(
      registry.activate(id: network, packet: [0, 0xaf]),
      WakeEvent(source: network, owner: 8, device: 3, cause: .networkPattern))

    XCTAssertTrue(registry.setEnabled(owner: 8, id: network, enabled: false))
    XCTAssertNil(registry.activate(id: network, packet: [0, 0xaf]))
    XCTAssertFalse(registry.unregister(owner: 7, id: network))
    XCTAssertTrue(registry.unregister(owner: 8, id: network))
    XCTAssertNil(registry.source(id: network))
    let replacement = registry.register(owner: 9, device: 4, kind: .interrupt, pattern: nil)
    XCTAssertNotEqual(replacement, 0)
    XCTAssertNotEqual(replacement, network)
    XCTAssertNil(registry.activate(id: network))
    registry.dropProcess(7)
    XCTAssertNil(registry.activate(id: timer))
    XCTAssertEqual(registry.count, 1)
    }
  }

  func testNonNetworkSourcesCannotCarryPatternsAndGenerationsRejectStaleIDs() throws {
    try withWakeSources(1) { registry in
      let filter = try XCTUnwrap(WakePattern(offset: 0, data: [1], mask: [1]))
      XCTAssertEqual(registry.register(owner: 1, device: 0, kind: .interrupt, pattern: nil), 0)
      XCTAssertEqual(
        registry.register(owner: 1, device: 0, kind: .networkPattern, pattern: filter), 0)
      XCTAssertEqual(registry.register(owner: 1, device: 1, kind: .timer, pattern: filter), 0)
      let first = registry.register(owner: 1, device: 1, kind: .interrupt, pattern: nil)
      XCTAssertNotEqual(first, 0)
      XCTAssertTrue(registry.unregister(owner: 1, id: first))
      let second = registry.register(owner: 1, device: 1, kind: .interrupt, pattern: nil)
      XCTAssertNotEqual(second, 0)
      XCTAssertNotEqual(first, second)
      XCTAssertFalse(registry.unregister(owner: 1, id: first))
      XCTAssertTrue(registry.unregister(owner: 1, id: second))
    }
  }

  func testSleepArmingSkipsDisabledSourcesAndRollsBackRefusalsInReverseOrder() {
    withWakeSources(4) { registry in
      let first = registry.register(owner: 1, device: 2, kind: .interrupt, pattern: nil)
      let disabled = registry.register(owner: 2, device: 3, kind: .interrupt, pattern: nil)
      let third = registry.register(owner: 3, device: 4, kind: .interrupt, pattern: nil)
      XCTAssertNotEqual(first, 0)
      XCTAssertNotEqual(disabled, 0)
      XCTAssertNotEqual(third, 0)
      XCTAssertTrue(registry.setEnabled(owner: 2, id: disabled, enabled: false))
      var scratchStorage = [UInt64](repeating: 0, count: registry.count)
      scratchStorage.withUnsafeMutableBufferPointer { scratch in
        var armTrace: [UInt64] = []
        var rollbackTrace: [UInt64] = []
        XCTAssertFalse(
          registry.armForSleep(
            token: 41, scratch: scratch,
            arm: { source, token in
              XCTAssertEqual(token, 41)
              armTrace.append(source.id)
              return source.id != third
            },
            disarm: { source, _ in rollbackTrace.append(source.id) }))
        XCTAssertEqual(armTrace, [first, third])
        XCTAssertEqual(rollbackTrace, [first])
        // Rollback cleared the armed mark, so normal running-state ownership
        // operations are immediately available again.
        XCTAssertTrue(registry.unregister(owner: 1, id: first))
      }
    }
  }

  func testArmedWakeSurvivesProcessTeardownUntilSuccessfulPlatformDisarm() {
    withWakeSources(3) { registry in
      let victim = registry.register(owner: 7, device: 2, kind: .interrupt, pattern: nil)
      let quiet = registry.register(owner: 8, device: 3, kind: .interrupt, pattern: nil)
      XCTAssertNotEqual(victim, 0)
      XCTAssertNotEqual(quiet, 0)
      XCTAssertTrue(registry.setEnabled(owner: 8, id: quiet, enabled: false))
      var scratchStorage = [UInt64](repeating: 0, count: registry.count)
      scratchStorage.withUnsafeMutableBufferPointer { scratch in
        XCTAssertTrue(
          registry.armForSleep(
            token: 73, scratch: scratch,
            arm: { _, _ in true }, disarm: { _, _ in }))
      }
      // Running-state reconfiguration cannot remove or rewrite the source while
      // it is the platform's armed wake path. Mandatory teardown is deferred
      // instead, so the wake remains attributable and validatable.
      XCTAssertFalse(registry.unregister(owner: 7, id: victim))
      XCTAssertFalse(registry.setEnabled(owner: 7, id: victim, enabled: false))
      registry.dropProcess(7)
      XCTAssertEqual(
        registry.activate(id: victim),
        WakeEvent(source: victim, owner: 7, device: 2, cause: .interrupt))
      XCTAssertEqual(registry.count, 2)

      var failFirstDisarm = true
      var disarmed: [UInt64] = []
      XCTAssertFalse(
        registry.disarmForSleep(token: 73) { source, token in
          XCTAssertEqual(token, 73)
          disarmed.append(source.id)
          if failFirstDisarm {
            failFirstDisarm = false
            return false
          }
          return true
        })
      XCTAssertEqual(disarmed, [victim])
      XCTAssertNotNil(registry.source(id: victim))
      XCTAssertTrue(
        registry.disarmForSleep(token: 73) { source, _ in
          disarmed.append(source.id)
          return true
        })
      XCTAssertEqual(disarmed, [victim, victim])
      XCTAssertNil(registry.source(id: victim))
      XCTAssertNil(registry.activate(id: victim))
      XCTAssertEqual(registry.count, 1)
      XCTAssertNotNil(registry.source(id: quiet))

      // The deferred-teardown mark is slot state, not a property of the next
      // registration recycled into that fixed storage.
      let replacement = registry.register(owner: 9, device: 2, kind: .interrupt, pattern: nil)
      XCTAssertNotEqual(replacement, 0)
      scratchStorage.withUnsafeMutableBufferPointer { scratch in
        XCTAssertTrue(
          registry.armForSleep(
            token: 75, scratch: scratch,
            arm: { _, _ in true }, disarm: { _, _ in }))
      }
      scratchStorage.withUnsafeMutableBufferPointer { scratch in
        XCTAssertFalse(
          registry.armForSleep(
            token: 76, scratch: scratch,
            arm: { _, _ in true }, disarm: { _, _ in }))
      }
      XCTAssertTrue(registry.disarmForSleep(token: 75, disarm: { _, _ in true }))
      XCTAssertNotNil(registry.source(id: replacement))
      XCTAssertTrue(registry.unregister(owner: 9, id: replacement))
    }
  }
}
