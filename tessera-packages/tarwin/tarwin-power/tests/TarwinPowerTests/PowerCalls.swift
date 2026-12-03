import TarwinPower
import XCTest

/// A kernel around the power calls: entitlements, handle tables, ports with
/// completion capacity and user memory, each as small as the calls need.
struct FakePowerHost: PowerCallHost {
  var now: UInt64 = 1_000
  var wakeLockEntitled: Set<UInt64> = []
  var wakeEntitled: Set<UInt64> = []
  var frontMost: UInt64 = 0
  var audioOutput: Set<UInt64> = []
  /// Port handles per process: handle → resolution.
  var ports: [UInt64: [UInt64: PowerPort]] = [:]
  var capacity: [UInt64: Int] = [:]
  var reserved: [UInt64: Int] = [:]
  var memory: [UInt64: [UInt8]] = [:]
  var memoryReads = 0
  var handleRoom = Int.max
  var nextHandle: UInt64 = 0x100
  var handles: [UInt64: UInt64] = [:]
  var completions: [(port: UInt64, key: UInt64, result: UInt64)] = []
  var audited: [WakeHolder] = []
  var ended: [(id: UInt64, state: WakeLockState)] = []
  var woken: [WakeAlarm] = []

  mutating func bootNow() -> UInt64 { now }
  mutating func holds(_ entitlement: PowerEntitlement, process: UInt64) -> Bool {
    switch entitlement {
    case .wakeLock: return wakeLockEntitled.contains(process)
    case .wake: return wakeEntitled.contains(process)
    }
  }
  mutating func isFrontMost(process: UInt64) -> Bool { frontMost == process }
  mutating func hasAudioOutput(process: UInt64) -> Bool { audioOutput.contains(process) }
  mutating func resolvePort(process: UInt64, handle: UInt64) -> PowerPort {
    ports[process]?[handle] ?? .invalidHandle
  }
  mutating func reserveCompletion(port: UInt64) -> Bool {
    guard reserved[port, default: 0] < capacity[port, default: 0] else { return false }
    reserved[port, default: 0] += 1
    return true
  }
  mutating func cancelCompletion(port: UInt64) { reserved[port, default: 0] -= 1 }
  mutating func copyReason(
    process: UInt64, address: UInt64, into: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    memoryReads += 1
    guard let bytes = memory[address], bytes.count >= into.count else { return false }
    for index in 0..<into.count { into[index] = bytes[index] }
    return true
  }
  mutating func installWakeLock(process: UInt64, lock: UInt64) -> UInt64? {
    guard handles.count < handleRoom else { return nil }
    nextHandle += 1
    handles[nextHandle] = lock
    return nextHandle
  }
  mutating func complete(port: UInt64, key: UInt64, result: UInt64) {
    reserved[port, default: 0] -= 1
    completions.append((port, key, result))
  }
  mutating func audit(_ holder: WakeHolder) { audited.append(holder) }
  mutating func wakeLockEnded(_ holder: WakeHolder, state: WakeLockState) {
    ended.append((holder.id, state))
  }
  mutating func wake(_ alarm: WakeAlarm) {
    reserved[alarm.port, default: 0] -= 1
    woken.append(alarm)
  }
}

private let second: UInt64 = 1_000_000_000

private func backend() -> PowerCallBackend {
  PowerCallBackend(
    policy: WakeLockPolicy(
      cpu: WakeLockKindPolicy(
        scope: .system, defaultTimeout: 30 * second, maximumTimeout: 600 * second)!,
      display: WakeLockKindPolicy(scope: .device(1), defaultTimeout: 0, maximumTimeout: 0)!,
      audio: WakeLockKindPolicy(scope: .device(2), defaultTimeout: 0, maximumTimeout: 0)!,
      network: WakeLockKindPolicy(
        scope: .device(3), defaultTimeout: 60 * second, maximumTimeout: 0)!)!)
}

/// Process 7 holds both entitlements and port handle 5 (kernel port 500).
private func host() -> FakePowerHost {
  var host = FakePowerHost()
  host.wakeLockEntitled = [7]
  host.wakeEntitled = [7]
  host.ports[7] = [5: .port(500), 6: .wrongType, 8: .accessDenied]
  host.ports[9] = [5: .port(900)]
  host.capacity = [500: 4, 900: 4]
  host.memory[0x4000] = Array("sync photos".utf8)
  return host
}

final class PowerCallTests: XCTestCase {
  func testAcquireCompletesWithAHandleToAnAttributedAuditedLock() {
    withWakeLocks(4) { locks in
      var host = host()
      let calls = backend()
      XCTAssertEqual(
        calls.acquireWakeLock(
          process: 7, kind: 0, reasonAddress: 0x4000, reasonLength: 11, timeout: 0, port: 5,
          key: 77, locks: &locks, host: &host), .ok)
      XCTAssertEqual(host.completions.count, 1)
      XCTAssertEqual(host.completions.first?.port, 500)
      XCTAssertEqual(host.completions.first?.key, 77)
      let lock = host.handles[host.completions[0].result]!
      let holder = locks.holder(id: lock)!
      XCTAssertEqual(holder.process, 7)
      XCTAssertEqual(holder.kind, .cpu)
      XCTAssertEqual(holder.reason, WakeLockReason(Array("sync photos".utf8)))
      XCTAssertEqual(host.audited, [holder])
      XCTAssertEqual(host.reserved[500], 0)
      XCTAssertTrue(locks.preventsSystemSleep())
      var seen: [WakeHolder] = []
      locks.forEachHolder { seen.append($0) }
      XCTAssertEqual(seen, [holder])
    }
  }

  func testCpuLockIsNeverUnlimitedAndTheTimeoutIsCapped() {
    withWakeLocks(4) { locks in
      var host = host()
      let calls = backend()
      func acquire(_ kind: UInt64, _ timeout: UInt64) -> WakeHolder? {
        guard
          calls.acquireWakeLock(
            process: 7, kind: kind, reasonAddress: 0, reasonLength: 0, timeout: timeout, port: 5,
            key: 0, locks: &locks, host: &host) == .ok
        else { return nil }
        return locks.holder(id: host.handles[host.completions.last!.result]!)
      }
      let byDefault = acquire(0, 0)!
      let asked = acquire(0, 5 * second)!
      let greedy = acquire(0, .max)!
      XCTAssertNotNil(byDefault.deadline)
      XCTAssertEqual(asked.deadline, host.now + 5 * second)
      XCTAssertGreaterThan(greedy.deadline!, asked.deadline!)
      XCTAssertNotEqual(greedy.deadline, .max)
      // The caller's shorter timeout wins over the default; the default
      // applies only to zero.
      XCTAssertLessThan(asked.deadline!, byDefault.deadline!)

      // Expiry ends the assertion, tells the object, and leaves it to close.
      host.now = asked.deadline!
      calls.expireWakeLocks(locks: &locks, host: &host)
      XCTAssertEqual(host.ended.map(\.id), [asked.id])
      XCTAssertEqual(host.ended.first?.state, .expired)
      XCTAssertEqual(locks.state(id: asked.id), .expired)
      XCTAssertTrue(locks.preventsSystemSleep())
      host.now = greedy.deadline!
      calls.expireWakeLocks(locks: &locks, host: &host)
      XCTAssertEqual(host.ended.count, 3)
      XCTAssertFalse(locks.preventsSystemSleep())
    }
  }

  func testSubsystemLocksFollowTheirKindsAuthority() {
    withWakeLocks(8) { locks in
      var host = host()
      let calls = backend()
      func acquire(_ process: UInt64, _ kind: UInt64) -> PowerCallOutcome {
        calls.acquireWakeLock(
          process: process, kind: kind, reasonAddress: 0, reasonLength: 0, timeout: 0, port: 5,
          key: 0, locks: &locks, host: &host)
      }
      // Process 9 has a port but no entitlement, is not front-most and plays
      // no audio.
      for kind in 0...3 { XCTAssertEqual(acquire(9, UInt64(kind)), .notEntitled) }
      // The entitlement alone opens Cpu and Network, not Display or Audio.
      XCTAssertEqual(acquire(7, 1), .notEntitled)
      XCTAssertEqual(acquire(7, 2), .notEntitled)
      XCTAssertEqual(acquire(7, 3), .ok)
      // Front-most and an output stream open Display and Audio with no
      // entitlement at all.
      host.frontMost = 9
      host.audioOutput = [9]
      XCTAssertEqual(acquire(9, 1), .ok)
      XCTAssertEqual(acquire(9, 2), .ok)
      XCTAssertEqual(acquire(9, 0), .notEntitled)
      // Subsystem locks hold their subsystem, not the whole system.
      XCTAssertFalse(locks.preventsSystemSleep())
      XCTAssertTrue(locks.preventsSleep(.device(1)))
      XCTAssertTrue(locks.preventsSleep(.device(2)))
      XCTAssertTrue(locks.preventsSleep(.device(3)))
      XCTAssertFalse(locks.preventsSleep(.device(4)))
      XCTAssertEqual(host.completions.map(\.port), [500, 900, 900])
    }
  }

  func testRefusalsCreateNothingAndAuthorityPrecedesUserMemory() {
    withWakeLocks(1) { locks in
      var host = host()
      let calls = backend()
      func acquire(
        process: UInt64 = 7, kind: UInt64 = 0, address: UInt64 = 0x4000, length: UInt64 = 11,
        port: UInt64 = 5
      ) -> PowerCallOutcome {
        calls.acquireWakeLock(
          process: process, kind: kind, reasonAddress: address, reasonLength: length, timeout: 0,
          port: port, key: 0, locks: &locks, host: &host)
      }
      XCTAssertEqual(acquire(kind: 4), .invalidArgument)
      XCTAssertEqual(acquire(kind: 1 << 32), .invalidArgument)
      XCTAssertEqual(acquire(length: 65), .invalidArgument)
      XCTAssertEqual(acquire(process: 9, address: 0xdead), .notEntitled)
      XCTAssertEqual(acquire(address: 0xdead, port: 4), .invalidHandle)
      XCTAssertEqual(acquire(address: 0xdead, port: 6), .wrongType)
      XCTAssertEqual(acquire(address: 0xdead, port: 8), .accessDenied)
      XCTAssertEqual(host.memoryReads, 0)
      XCTAssertEqual(acquire(address: 0xdead), .invalidArgument)
      XCTAssertEqual(host.memoryReads, 1)

      // A port with no room for the completion, a full handle table and a
      // full lock table are all limits, and each leaves nothing behind.
      host.capacity[500] = 0
      XCTAssertEqual(acquire(), .limit)
      host.capacity[500] = 4
      host.handleRoom = 0
      XCTAssertEqual(acquire(), .limit)
      host.handleRoom = .max
      XCTAssertEqual(locks.count, 0)
      XCTAssertEqual(host.reserved[500, default: 0], 0)
      XCTAssertEqual(acquire(), .ok)
      XCTAssertEqual(acquire(), .limit)
      XCTAssertEqual(locks.count, 1)
      XCTAssertEqual(host.reserved[500], 0)
      XCTAssertEqual(host.completions.count, 1)
      XCTAssertEqual(host.audited.count, 1)
      XCTAssertTrue(host.ended.isEmpty)
    }
  }

  func testRevocationEndsTheAssertionOnceAndKeepsTheObject() {
    withWakeLocks(2) { locks in
      var host = host()
      let calls = backend()
      XCTAssertEqual(
        calls.acquireWakeLock(
          process: 7, kind: 0, reasonAddress: 0, reasonLength: 0, timeout: 0, port: 5, key: 0,
          locks: &locks, host: &host), .ok)
      let lock = host.handles[host.completions[0].result]!
      XCTAssertTrue(calls.revokeWakeLock(lock, locks: &locks, host: &host))
      XCTAssertFalse(calls.revokeWakeLock(lock, locks: &locks, host: &host))
      XCTAssertEqual(host.ended.map(\.id), [lock])
      XCTAssertEqual(host.ended.first?.state, .revoked)
      XCTAssertFalse(locks.preventsSystemSleep())
      XCTAssertEqual(locks.state(id: lock), .revoked)
      // A revoked lock does not expire a second time.
      host.now = .max
      calls.expireWakeLocks(locks: &locks, host: &host)
      XCTAssertEqual(host.ended.count, 1)
      XCTAssertTrue(locks.release(lock))
      XCTAssertEqual(locks.count, 0)
    }
  }

  func testScheduledWakeSurvivesItsProcessAndCompletesOnceWhenDue() {
    withWakeAlarms(2) { alarms in
      var host = host()
      let calls = backend()
      func schedule(_ process: UInt64, _ deadline: UInt64, port: UInt64 = 5, key: UInt64 = 1)
        -> PowerCallOutcome
      {
        calls.scheduleWake(
          process: process, deadline: deadline, tolerance: 10, port: port, key: key,
          alarms: &alarms, host: &host)
      }
      XCTAssertEqual(schedule(9, 2_000), .notEntitled)
      XCTAssertEqual(schedule(7, 2_000, port: 4), .invalidHandle)
      XCTAssertEqual(schedule(7, 2_000, port: 6), .wrongType)
      XCTAssertEqual(schedule(7, 2_000, port: 8), .accessDenied)
      XCTAssertEqual(alarms.count, 0)
      XCTAssertEqual(schedule(7, 3_000, key: 30), .ok)
      XCTAssertEqual(schedule(7, 2_000, key: 20), .ok)
      XCTAssertEqual(schedule(7, 4_000), .limit)
      XCTAssertEqual(host.reserved[500], 2)

      // The process exits: its entitlements and handles are gone, the wakes
      // are not.
      host.wakeEntitled = []
      host.ports[7] = nil
      XCTAssertEqual(calls.deliverWakes(limit: 8, alarms: &alarms, host: &host), 0)
      host.now = 2_000
      XCTAssertEqual(calls.deliverWakes(limit: 8, alarms: &alarms, host: &host), 1)
      XCTAssertEqual(host.woken.map(\.key), [20])
      XCTAssertEqual(host.woken.first?.process, 7)
      XCTAssertEqual(host.woken.first?.port, 500)
      host.now = 10_000
      XCTAssertEqual(calls.deliverWakes(limit: 8, alarms: &alarms, host: &host), 1)
      XCTAssertEqual(calls.deliverWakes(limit: 8, alarms: &alarms, host: &host), 0)
      XCTAssertEqual(host.woken.map(\.key), [20, 30])
      XCTAssertEqual(host.reserved[500], 0)
    }
  }

  func testDeliveryIsBoundedAndCancellationReturnsTheReservation() {
    withWakeAlarms(4) { alarms in
      var host = host()
      let calls = backend()
      for key in 1...4 {
        XCTAssertEqual(
          calls.scheduleWake(
            process: 7, deadline: UInt64(key) * 100, tolerance: 0, port: 5, key: UInt64(key),
            alarms: &alarms, host: &host), .ok)
      }
      // A full port refuses the fifth before the registry is asked.
      XCTAssertEqual(
        calls.scheduleWake(
          process: 7, deadline: 1, tolerance: 0, port: 5, key: 5, alarms: &alarms, host: &host),
        .limit)
      var third: UInt64 = 0
      alarms.forEachActive { if $0.key == 3 { third = $0.id } }
      XCTAssertTrue(calls.cancelWake(third, alarms: &alarms, host: &host))
      XCTAssertFalse(calls.cancelWake(third, alarms: &alarms, host: &host))
      XCTAssertEqual(host.reserved[500], 3)
      host.now = 10_000
      XCTAssertEqual(calls.deliverWakes(limit: 2, alarms: &alarms, host: &host), 2)
      XCTAssertEqual(host.woken.map(\.key), [1, 2])
      XCTAssertEqual(calls.deliverWakes(limit: 2, alarms: &alarms, host: &host), 1)
      XCTAssertEqual(host.woken.map(\.key), [1, 2, 4])
      XCTAssertEqual(host.reserved[500], 0)
    }
  }

  func testPowerReadCopiesTheRecordAtItsPublishedOffsets() {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    var record = [UInt8](repeating: 0xAA, count: 64)
    // Nothing has been published: there is no record to copy.
    XCTAssertFalse(
      record.withUnsafeMutableBytes { copyPowerInfo(from: UnsafeRawBufferPointer(page), into: $0) })
    let sample = PowerSample(
      percent: 72, state: 1, external: 3, thermal: .serious, lowPower: true,
      timeToEmpty: 0x0102_0304_0506_0708, timeToFull: 9, drawMilliwatts: 3_456, cpuThrottle: 25,
      gpuThrottle: 40, updated: 0x1122_3344_5566_7788)!
    XCTAssertTrue(writer.publish(sample) {})
    XCTAssertTrue(
      record.withUnsafeMutableBytes { copyPowerInfo(from: UnsafeRawBufferPointer(page), into: $0) })
    // What a trapping reader receives is what a mapping reader sees.
    XCTAssertEqual(record, Array(UnsafeRawBufferPointer(page)[0..<64]))
    func u32(_ offset: Int) -> UInt32 {
      record.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
    func u64(_ offset: Int) -> UInt64 {
      record.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }
    XCTAssertEqual(u32(0), sample.percent)
    XCTAssertEqual(u32(4), sample.state)
    XCTAssertEqual(u32(8), sample.external)
    XCTAssertEqual(u32(12), 2)
    XCTAssertEqual(record[16], 1)
    XCTAssertEqual(u64(24), sample.timeToEmpty)
    XCTAssertEqual(u64(32), sample.timeToFull)
    XCTAssertEqual(u32(40), sample.drawMilliwatts)
    XCTAssertEqual(u32(44), sample.cpuThrottle)
    XCTAssertEqual(u32(48), sample.gpuThrottle)
    XCTAssertEqual(u64(56), sample.updated)
    var short = [UInt8](repeating: 0, count: 63)
    XCTAssertFalse(
      short.withUnsafeMutableBytes { copyPowerInfo(from: UnsafeRawBufferPointer(page), into: $0) })
  }
}
