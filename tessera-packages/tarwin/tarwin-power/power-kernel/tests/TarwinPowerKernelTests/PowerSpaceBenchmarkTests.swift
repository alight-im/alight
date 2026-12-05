import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// A power call resolves a port, takes one table slot and one object slot
/// from free chains and posts one packet; a close finds the object through
/// its koid index; a wake is one heap step. None of it may cost more when
/// thousands of other wake locks and wake alarms exist (Tarwin §26.2:
/// suspend admission and every acquisition stay constant work).
final class PowerSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one lock's acquire + close + reclaim, for one
  /// admission read, and for one wake's schedule + delivery, while
  /// `population` other locks and alarms stand: the fastest of equal
  /// batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (life: Double, admit: Double, wake: Double) {
    let failed = (Double.infinity, Double.infinity, Double.infinity)
    // Standing locks never expire here: the audio kind has no deadline.
    let host = Host(
      locks: population + 8, alarms: population + 8, objects: population + 64,
      policy: Host.policy(cpuDefault: 1 << 40, cpuMaximum: 1 << 41))
    host.recording = false
    var client = Client(host, handles: population + 64)
    let standing = host.port(packets: population + 8)
    let standingName = client.install(standing)
    let far: UInt64 = 1 << 50
    for index in 0..<population {
      let made = client.powerCalls.call(TarwinCall.wakeLockAcquire, [0, 0, 0, 0, standingName, 1]).status
      let taken = host.take(standing) != nil
      let scheduled = client.schedule(deadline: far + UInt64(index), port: standingName)
      guard made == 0, taken, scheduled == 0 else {
        XCTFail("the standing population could not be built: \(index) \(made) \(taken) \(scheduled)")
        return failed
      }
    }
    let port = host.port(packets: 8)
    let name = client.install(port)
    let batches = 12
    let rounds = 400
    var life = UInt64.max
    var admit = UInt64.max
    var wake = UInt64.max
    var prevented = 0
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard
          client.powerCalls.call(TarwinCall.wakeLockAcquire, [0, 0, 0, 0, name, 2]).status == 0,
          let packet = host.take(port),
          client.handles.call(TarwinCall.handleClose, [packet.result0]).status == 0
        else {
          XCTFail("the lock's life failed")
          return failed
        }
        host.power.pointee.settle(machine: host.machine)
        host.power.pointee.reclaim()
      }
      life = min(life, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        if host.power.pointee.withState(machine: host.machine, { locks, _ in locks.preventsSystemSleep() }) {
          prevented += 1
        }
      }
      admit = min(admit, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let now = host.read { $0.boot }
        guard client.schedule(deadline: now + 1, port: name) == 0 else {
          XCTFail("the wake could not be scheduled")
          return failed
        }
        host.read { $0.boot = now + 1 }
        _ = host.power.pointee.service(machine: host.machine)
        guard host.take(port) != nil else {
          XCTFail("the wake was not delivered")
          return failed
        }
      }
      wake = min(wake, Self.nanoseconds() - start)
    }
    XCTAssertEqual(prevented, batches * rounds)
    let per = Double(rounds)
    return (Double(life) / per, Double(admit) / per, Double(wake) / per)
  }

  /// Nanoseconds for one admitted sleep cycle with the fixed three-device
  /// plane when the wake-lock, wake-alarm and object tables have `capacity`
  /// slots. Admission and completion must not scan empty capacity.
  private func measureSleep(capacity: Int) -> Double {
    let host = Host(locks: capacity, alarms: capacity, objects: capacity + 64)
    host.recording = false
    let resources = Resources(host)
    var service = Service(host, resources)
    let batches = 8
    let rounds = 100
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let result = service.calls.call(TarwinCall.powerSleep, [service.power, 0])
        guard result.status == 0, result.first == 0 else {
          XCTFail("the sleep cycle failed")
          return Double.infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testSleepCallDoesNotSlowDownWithEmptyTableCapacity() {
    let small = measureSleep(capacity: 16)
    let large = measureSleep(capacity: 4096)
    print("power sleep ns/cycle with 16 and 4096 table slots: \(small) \(large)")
    // 256 times the capacity; a scan of empty slots or completed history
    // would cost far more than this.
    XCTAssertLessThan(large, small * 6 + 20_000)
  }

  func testPowerCallsDoNotSlowDownWithStandingLocksAndAlarms() {
    let small = measure(population: 16)
    let large = measure(population: 4096)
    print(
      "power space ns/op with 16 and 4096 standing locks and alarms: "
        + "acquire+close \(small.life) \(large.life), admission \(small.admit) \(large.admit), "
        + "schedule+wake \(small.wake) \(large.wake)")
    // 256 times the population; a walk of it would cost far more than this.
    XCTAssertLessThan(large.life, small.life * 6 + 2_000)
    XCTAssertLessThan(large.admit, small.admit * 6 + 2_000)
    XCTAssertLessThan(large.wake, small.wake * 6 + 2_000)
  }
}
