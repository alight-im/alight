import Foundation
import TarwinABI
import TarwinSyscall
import TarwinIPC
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import XCTest

final class PowerSpaceTests: XCTestCase {
  // MARK: Power.read

  func testPowerReadCopiesThePublishedSampleToTheCaller() {
    let host = Host()
    var client = Client(host)
    XCTAssertEqual(client.powerCalls.call(TarwinCall.powerRead, [Host.userBase]).status, 0)
    let first = host.bytes(at: Host.userBase, count: 64)
    XCTAssertTrue(
      host.powerPage.pointee.publishService(
        percent: 12, state: 1, external: 0, lowPower: false, timeToEmpty: 3_600,
        timeToFull: 0, drawMilliwatts: 4_200, gpuThrottle: 0, thermal: .nominal, at: 99,
        notify: {}))
    XCTAssertEqual(client.powerCalls.call(TarwinCall.powerRead, [Host.userBase]).status, 0)
    let second = host.bytes(at: Host.userBase, count: 64)
    XCTAssertNotEqual(first, second, "a new sample must be what the next read returns")
    // The record is the one the page reader decodes.
    var expected = [UInt8](repeating: 0, count: 64)
    expected.withUnsafeMutableBytes {
      XCTAssertTrue(copyPowerInfo(from: UnsafeRawBufferPointer(host.page), into: $0))
    }
    XCTAssertEqual(second, expected)
    // An address outside user memory is refused and nothing is written.
    XCTAssertEqual(client.powerCalls.call(TarwinCall.powerRead, [8]).status, status(1))
  }

  // MARK: WakeLock.acquire

  func testAcquireDeliversAHandleThatHoldsPowerUntilItIsClosed() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
    XCTAssertEqual(client.acquire(reason: "backup", port: name, key: 41), 0)
    let packet = host.take(port)
    XCTAssertEqual(packet?.key, 41)
    XCTAssertEqual(packet?.error, 0)
    XCTAssertEqual(packet?.kind, 9)
    let lock = packet?.result0 ?? 0
    XCTAssertNotEqual(lock, 0)
    XCTAssertNil(host.take(port), "one acquisition is one completion")
    XCTAssertTrue(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
    XCTAssertEqual(host.power.pointee.objectCount, 1)
    XCTAssertEqual(host.retains(port), 0, "the call gives its port back")
    // The acquisition was audited with who, what and why.
    let audits = host.read { $0.audits }
    XCTAssertEqual(audits.count, 1)
    XCTAssertEqual(audits.first?.process, client.koid)
    XCTAssertEqual(audits.first?.kind, .cpu)
    XCTAssertEqual(audits.first?.reason, WakeLockReason(Array("backup".utf8)))
    // The handle is a WakeLock that cannot be written or signalled.
    XCTAssertEqual(client.signals(lock) & TarwinSignal.peerClosed, 0)
    // Closing releases.
    client.close(lock)
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
    XCTAssertEqual(host.power.pointee.objectCount, 0)
  }

  func testADuplicateKeepsTheLockHeldUntilTheLastHandleCloses() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(port: name), 0)
    let lock = host.take(port)!.result0
    let copy = client.handles.call(TarwinCall.handleDuplicate, [lock, KernelPowerSpace.wakeLockRights])
    XCTAssertEqual(copy.status, 0)
    client.close(lock)
    XCTAssertTrue(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
    client.close(copy.first)
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
  }

  func testAuthorityIsDecidedBeforeThePortAndTheReason() {
    let host = Host()
    var plain = Client(host, entitlements: 0)
    let port = host.port(packets: 4)
    let name = plain.install(port)
    // No entitlement: refused whatever the port or the reason are.
    XCTAssertEqual(plain.acquire(port: name), status(5))
    XCTAssertEqual(plain.acquire(port: 0xdead), status(5))
    XCTAssertEqual(
      plain.powerCalls.call(TarwinCall.wakeLockAcquire, [0, Host.userBase + 4096, 8, 0, name, 1]).status,
      status(5), "an unentitled caller learns nothing about its reason")
    // Display belongs to the front-most application without an entitlement.
    XCTAssertEqual(plain.acquire(kind: 1, port: name), status(5))
    host.read { _ = $0.frontMost.insert(plain.koid) }
    XCTAssertEqual(plain.acquire(kind: 1, port: name), 0)
    // Audio belongs to a process with an output stream.
    XCTAssertEqual(plain.acquire(kind: 2, port: name), status(5))
    host.read { _ = $0.audio.insert(plain.koid) }
    XCTAssertEqual(plain.acquire(kind: 2, port: name), 0)
    XCTAssertFalse(
      host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() },
      "display and audio locks are not system locks")
    XCTAssertTrue(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSleep(.device(1)) })
    XCTAssertTrue(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSleep(.device(2)) })
  }

  func testThePortIsCheckedByTypeThenRights() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let readOnly = client.install(port, rights: TarwinRights.read)
    let notAPort = client.install(host.other(), rights: TarwinRights.write)
    XCTAssertEqual(client.acquire(port: 0xdead), status(2))
    XCTAssertEqual(client.acquire(port: notAPort), status(3))
    XCTAssertEqual(client.acquire(port: readOnly), status(4))
    XCTAssertEqual(client.schedule(deadline: 5_000, port: 0xdead), status(2))
    XCTAssertEqual(client.schedule(deadline: 5_000, port: notAPort), status(3))
    XCTAssertEqual(client.schedule(deadline: 5_000, port: readOnly), status(4))
    XCTAssertEqual(host.power.pointee.objectCount, 0)
    XCTAssertEqual(host.retains(port), 0)
    XCTAssertNil(host.take(port))
    XCTAssertTrue(host.read { $0.audits.isEmpty })
  }

  func testAFaultingReasonIsInvalidArgumentForAnEntitledCaller() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    let unmapped = Host.userBase + UInt64(host.wordCount * 8)
    XCTAssertEqual(
      client.powerCalls.call(TarwinCall.wakeLockAcquire, [0, unmapped, 8, 0, name, 1]).status,
      status(1))
    XCTAssertEqual(host.power.pointee.objectCount, 0)
    XCTAssertNil(host.take(port))
    XCTAssertEqual(host.retains(port), 0)
  }

  func testAFullPortLeavesNoHandleNoLockAndNoCompletion() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 1)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(port: name, key: 1), 0)
    // The one packet is unread: the next acquisition has no room.
    XCTAssertEqual(client.acquire(port: name, key: 2), status(33))
    let held = host.power.pointee.withState(machine: host.machine) { locks, _ in
      var count = 0
      locks.forEachHolder { _ in count += 1 }
      return count
    }
    XCTAssertEqual(held, 1, "the refused acquisition holds nothing")
    host.power.pointee.settle(machine: host.machine)
    XCTAssertEqual(host.power.pointee.objectCount, 1)
    XCTAssertEqual(host.read { $0.audits.count }, 1, "a refused acquisition is not audited as held")
    let first = host.take(port)
    XCTAssertEqual(first?.key, 1)
    XCTAssertNil(host.take(port))
    // With room again the same call succeeds and names a fresh handle.
    XCTAssertEqual(client.acquire(port: name, key: 3), 0)
    let third = host.take(port)
    XCTAssertEqual(third?.key, 3)
    XCTAssertNotEqual(third?.result0, first?.result0)
  }

  func testAFullTableIsALimitAndClosingMakesRoom() {
    let host = Host(locks: 2)
    var client = Client(host)
    let port = host.port(packets: 8)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(port: name), 0)
    XCTAssertEqual(client.acquire(port: name), 0)
    XCTAssertEqual(client.acquire(port: name), status(33))
    let lock = host.take(port)!.result0
    client.close(lock)
    XCTAssertEqual(client.acquire(port: name), 0)
  }

  // MARK: Expiry, revocation and information

  func testACpuLockExpiresAtItsDeadlineAndItsHandleReportsIt() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(reason: "upload", timeout: 300, port: name), 0)
    let lock = host.take(port)!.result0
    let acquired = host.read { $0.boot }
    XCTAssertEqual(host.read { $0.announced.last }, acquired + 300, "the kernel is told when to come back")
    var info = client.info(lock)
    XCTAssertEqual(info.status, 0)
    XCTAssertEqual(info.record.count, 96)
    XCTAssertEqual(word(info.record, 0, 4), UInt64(WakeLockState.active.rawValue))
    XCTAssertEqual(word(info.record, 4, 4), 0)
    XCTAssertEqual(word(info.record, 8, 8), client.koid)
    XCTAssertEqual(word(info.record, 16, 8), acquired + 300)
    XCTAssertEqual(word(info.record, 24, 8), 6)
    XCTAssertEqual(Array(info.record[32..<38]), Array("upload".utf8))
    // Before the deadline nothing ends.
    host.read { $0.boot = acquired + 299 }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    XCTAssertEqual(client.signals(lock) & TarwinSignal.peerClosed, 0)
    let changes = host.read { $0.signalChanges }
    host.read { $0.boot = acquired + 300 }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
    XCTAssertNotEqual(client.signals(lock) & TarwinSignal.peerClosed, 0)
    XCTAssertEqual(host.read { $0.signalChanges }, changes + 1)
    XCTAssertEqual(host.read { $0.announced.last }, .max)
    let expired = host.read { $0.wakeLockEnds }
    XCTAssertEqual(expired.count, 1)
    XCTAssertEqual(expired.first?.state, .expired)
    XCTAssertEqual(expired.first?.holder.process, client.koid)
    XCTAssertEqual(expired.first?.holder.kind, .cpu)
    info = client.info(lock)
    XCTAssertEqual(word(info.record, 0, 4), UInt64(WakeLockState.expired.rawValue))
    // The object lives until its handle closes.
    XCTAssertEqual(host.power.pointee.objectCount, 1)
    client.close(lock)
    XCTAssertEqual(host.power.pointee.objectCount, 0)
  }

  func testSuspendAdmissionSeesAnExpiredLockAsGoneWithoutATimer() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(timeout: 50, port: name), 0)
    host.read { $0.boot += 50 }
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
  }

  func testRevocationEndsTheLockAndWakesAWaiter() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(kind: 3, reason: "push", port: name), 0)
    let lock = host.take(port)!.result0
    var id: UInt64 = 0
    host.power.pointee.withState(machine: host.machine) { locks, _ in
      locks.forEachHolder { id = $0.id }
    }
    XCTAssertNotEqual(id, 0)
    XCTAssertTrue(host.power.pointee.revoke(id, machine: host.machine))
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSleep(.device(3)) })
    XCTAssertNotEqual(client.signals(lock) & TarwinSignal.peerClosed, 0)
    let revoked = host.read { $0.wakeLockEnds }
    XCTAssertEqual(revoked.count, 1)
    XCTAssertEqual(revoked.first?.state, .revoked)
    XCTAssertEqual(revoked.first?.holder.process, client.koid)
    XCTAssertEqual(revoked.first?.holder.kind, .network)
    let info = client.info(lock)
    XCTAssertEqual(word(info.record, 0, 4), UInt64(WakeLockState.revoked.rawValue))
    XCTAssertEqual(word(info.record, 4, 4), 3)
    XCTAssertFalse(host.power.pointee.revoke(id, machine: host.machine), "a lock is revoked once")
    let changes = host.read { $0.signalChanges }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    XCTAssertEqual(host.read { $0.signalChanges }, changes, "an ended lock does not end again")
    XCTAssertEqual(host.read { $0.wakeLockEnds.count }, 1, "an ended lock is not observed again")
    client.close(lock)
    XCTAssertFalse(host.power.pointee.revoke(id, machine: host.machine))
  }

  func testInformationValidatesItsBufferAndVersion() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(port: name), 0)
    let lock = host.take(port)!.result0
    XCTAssertEqual(client.info(lock, bytes: 95).status, status(7))
    let wrongVersion = client.properties.call(
      TarwinCall.objectInfo, [lock, UInt64(TarwinKind.wakeLock), 2, Host.userBase, 96])
    XCTAssertEqual(wrongVersion.status, status(10))
    let inspectable = client.install(port, rights: TarwinRights.write | TarwinRights.inspect)
    XCTAssertEqual(client.info(inspectable).status, status(10), "a port has no WakeLock record")
  }

  // MARK: Slots

  func testASlotIsReusedOnlyAfterItsGracePeriod() {
    let host = Host(locks: 2, objects: 2)
    var client = Client(host)
    let port = host.port(packets: 8)
    let name = client.install(port)
    for _ in 0..<2 { XCTAssertEqual(client.acquire(port: name), 0) }
    let first = host.take(port)!.result0
    let second = host.take(port)!.result0
    client.close(first)
    client.close(second)
    XCTAssertEqual(host.power.pointee.retiredCount, 2)
    // The table has room again but the object pool does not until reclaim.
    XCTAssertEqual(client.acquire(port: name), status(33))
    let held = host.power.pointee.withState(machine: host.machine) { locks, _ in
      var count = 0
      locks.forEachHolder { _ in count += 1 }
      return count
    }
    XCTAssertEqual(held, 0, "a lock with no object holds nothing")
    var freed = 0
    for _ in 0..<4 where freed < 2 { freed += host.power.pointee.reclaim() }
    XCTAssertEqual(freed, 2)
    XCTAssertEqual(host.power.pointee.retiredCount, 0)
    XCTAssertEqual(client.acquire(port: name), 0)
    let again = host.take(port)!.result0
    XCTAssertEqual(client.info(again).status, 0)
    // The stale names do not reach the new object.
    XCTAssertEqual(client.info(first).status, status(2))
  }

  // MARK: Power.scheduleWake

  func testAScheduledWakeCompletesAtItsDeadlineAndResumesTheProcess() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    let now = host.read { $0.boot }
    XCTAssertEqual(client.schedule(deadline: now + 500, tolerance: 100, port: name, key: 77), 0)
    XCTAssertNil(host.take(port), "the completion is the wake itself")
    // A pending wake does not hold back another completion on its port.
    XCTAssertEqual(client.acquire(port: name, key: 78), 0)
    let lock = host.take(port)
    XCTAssertEqual(lock?.key, 78)
    client.close(lock?.result0 ?? 0)
    XCTAssertEqual(host.read { $0.announced.last }, now + 500)
    XCTAssertEqual(host.retains(port), 1, "the alarm keeps its port")
    XCTAssertEqual(host.read { $0.announced.last }, now + 500)
    XCTAssertEqual(
      host.power.pointee.withState(machine: host.machine) { _, alarms in alarms.nextWakeLimit },
      now + 600)
    host.read { $0.boot = now + 499 }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    XCTAssertNil(host.take(port))
    XCTAssertTrue(host.read { $0.resumed.isEmpty })
    host.read { $0.boot = now + 500 }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    let packet = host.take(port)
    XCTAssertEqual(packet?.key, 77)
    XCTAssertEqual(packet?.error, 0)
    XCTAssertEqual(packet?.kind, 9)
    XCTAssertEqual(packet?.result1, now + 500)
    XCTAssertNil(host.take(port))
    XCTAssertEqual(host.retains(port), 0)
    let resumed = host.read { $0.resumed }
    XCTAssertEqual(resumed.count, 1)
    XCTAssertEqual(resumed.first?.process, client.koid)
    XCTAssertEqual(resumed.first?.deadline, now + 500)
    XCTAssertEqual(host.read { $0.announced.last }, .max)
    // Delivered once.
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    XCTAssertEqual(host.read { $0.resumed.count }, 1)
  }

  func testScheduleWakeNeedsItsEntitlement() {
    let host = Host()
    var client = Client(host, entitlements: TarwinEntitlement.powerWakeLock)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.schedule(deadline: 5_000, port: name), status(5))
    XCTAssertEqual(client.schedule(deadline: 5_000, port: 0xdead), status(5))
    XCTAssertEqual(host.retains(port), 0)
  }

  func testPortCancelWithdrawsAScheduledWake() {
    let host = Host()
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    let now = host.read { $0.boot }
    XCTAssertEqual(client.schedule(deadline: now + 500, port: name, key: 5), 0)
    XCTAssertEqual(client.schedule(deadline: now + 700, port: name, key: 6), 0)
    XCTAssertEqual(host.cancel(port, key: 5), 1)
    let cancelled = host.take(port)
    XCTAssertEqual(cancelled?.key, 5)
    XCTAssertEqual(cancelled?.error, 26)
    XCTAssertEqual(host.retains(port), 1, "only the other alarm still keeps the port")
    XCTAssertEqual(host.read { $0.announced.last }, now + 700)
    host.read { $0.boot = now + 1_000 }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    let resumed = host.read { $0.resumed }
    XCTAssertEqual(resumed.count, 1, "a cancelled wake resumes nothing")
    XCTAssertEqual(resumed.first?.deadline, now + 700)
    XCTAssertEqual(host.take(port)?.key, 6)
    XCTAssertNil(host.take(port))
    XCTAssertEqual(host.retains(port), 0)
    XCTAssertEqual(host.cancel(port, key: 6), 0, "a delivered wake cannot be cancelled")
  }

  func testAFullPortOrRegistryRefusesAWakeAndKeepsNothing() {
    let host = Host(alarms: 2)
    var client = Client(host)
    let small = host.port(packets: 1)
    let smallName = client.install(small)
    let now = host.read { $0.boot }
    XCTAssertEqual(client.schedule(deadline: now + 10, port: smallName), 0)
    XCTAssertEqual(client.schedule(deadline: now + 20, port: smallName), status(33))
    XCTAssertEqual(host.retains(small), 1)
    XCTAssertEqual(
      host.power.pointee.withState(machine: host.machine) { _, alarms in alarms.count }, 1)
    let wide = host.port(packets: 8)
    let wideName = client.install(wide)
    XCTAssertEqual(client.schedule(deadline: now + 30, port: wideName), 0)
    XCTAssertEqual(client.schedule(deadline: now + 40, port: wideName), status(33))
    XCTAssertEqual(host.retains(wide), 1)
    // A full registry still decides authority and the port first.
    XCTAssertEqual(client.schedule(deadline: now + 40, port: 0xdead), status(2))
    host.read { $0.boot = now + 100 }
    XCTAssertFalse(host.power.pointee.service(machine: host.machine))
    XCTAssertEqual(host.read { $0.resumed.map(\.deadline) }, [now + 10, now + 30])
    XCTAssertNil(host.take(wide).flatMap { _ in host.take(wide) }, "no completion for a refused wake")
    XCTAssertEqual(client.schedule(deadline: now + 200, port: wideName), 0)
  }

  func testWakesAreDeliveredEarliestFirstInBoundedBatches() {
    let host = Host(alarms: 8)
    var client = Client(host)
    let port = host.port(packets: 8)
    let name = client.install(port)
    let now = host.read { $0.boot }
    for offset in [40, 10, 30, 20, 50] as [UInt64] {
      XCTAssertEqual(client.schedule(deadline: now + offset, port: name, key: offset), 0)
    }
    host.read { $0.boot = now + 45 }
    XCTAssertTrue(host.power.pointee.service(machine: host.machine, limit: 2), "more may be due")
    XCTAssertTrue(host.power.pointee.service(machine: host.machine, limit: 2))
    XCTAssertFalse(host.power.pointee.service(machine: host.machine, limit: 2))
    XCTAssertEqual(host.read { $0.resumed.map(\.deadline) }, [10, 20, 30, 40].map { now + $0 })
    // A wake still pending does not hold back the ones that were delivered.
    var keys: [UInt64] = []
    while let packet = host.take(port) { keys.append(packet.key) }
    XCTAssertEqual(keys, [10, 20, 30, 40])
    XCTAssertEqual(host.read { $0.announced.last }, now + 50)
  }

  // MARK: Concurrency

  func testThreadsAcquireAndCloseWhileTheKernelExpiresAndReclaims() {
    let host = Host(locks: 16, objects: 64, userWords: 64)
    host.recording = false
    let workers = 4
    let rounds = 300
    var runs: [Running<Int>] = []
    for worker in 0..<workers {
      runs.append(
        Running {
          var client = Client(host)
          let port = host.port(packets: 4)
          let name = client.install(port)
          var held = 0
          for round in 0..<rounds {
            // No reason bytes: the threads share one user memory.
            let made = client.powerCalls.call(
              TarwinCall.wakeLockAcquire, [0, 0, 0, 0, name, UInt64(worker * 1_000 + round)])
            if made.status == 0 {
              let lock = host.take(port)!.result0
              held += 1
              XCTAssertEqual(client.handles.call(TarwinCall.handleClose, [lock]).status, 0)
              host.power.pointee.settle(machine: host.machine)
            } else {
              XCTAssertEqual(made.status, status(33))
              host.power.pointee.reclaim()
            }
          }
          return held
        })
    }
    let kernel = Running<Int> {
      var passes = 0
      for _ in 0..<2_000 {
        host.read { $0.boot += 1 }
        _ = host.power.pointee.service(machine: host.machine)
        host.power.pointee.reclaim()
        passes += 1
      }
      return passes
    }
    var total = 0
    for run in runs { total += run.result() ?? 0 }
    XCTAssertNotNil(kernel.result())
    XCTAssertGreaterThan(total, 0)
    host.power.pointee.settle(machine: host.machine)
    XCTAssertEqual(host.power.pointee.objectCount, 0)
    XCTAssertEqual(host.power.pointee.pendingCount, 0)
    XCTAssertFalse(host.power.pointee.withState(machine: host.machine) { l, _ in l.preventsSystemSleep() })
    var freed = 0
    for _ in 0..<8 { freed += host.power.pointee.reclaim() }
    XCTAssertEqual(host.power.pointee.retiredCount, 0)
  }
}

/// Run `body` on its own thread and wait for its result.
final class Running<T>: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var value: T?
  private struct Body: @unchecked Sendable { let run: () -> T }
  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }
  func result(file: StaticString = #filePath, line: UInt = #line) -> T? {
    guard done.wait(timeout: .now() + 120) == .success else {
      XCTFail("the thread never returned", file: file, line: line)
      return nil
    }
    return value
  }
}
