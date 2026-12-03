import Foundation
import Synchronization
import TarwinABI
import TarwinSyscall
import XCTest

/// Timer.create, Timer.set, the fire, Timer.cancel and the close go through
/// the timer space on every call. Their cost must not grow with the number
/// of other timers armed in the same shard (Tarwin §17.2, §32: 65,536
/// timers per process).
final class TimerSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one create + set + fire + wait + close, for one set +
  /// fire + wait on a timer that stays, and for one set + cancel + wait on
  /// it, while `population` other timers stay armed in the one shard: the
  /// fastest of equal batches, so a preemption on the shared host does not
  /// count.
  private func measure(population: Int) -> (life: Double, fire: Double, cancel: Double) {
    let failed = (Double.infinity, Double.infinity, Double.infinity)
    let host = Host(
      channels: 1, ports: 2, portCapacity: population + 16, timers: population + 64,
      timerShards: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: population + 32))
    let port = kernel.kernel.create()
    for index in 0..<population {
      let timer = kernel.timer()
      // Deadlines in no order, all far beyond the measured ones.
      let far = UInt64(1 << 40) + UInt64((index &* 7919) % 100_003)
      guard kernel.set(timer, at: far, port: port, key: far) == 0 else {
        XCTFail("the population could not be armed")
        return failed
      }
    }
    let standing = kernel.timer()
    XCTAssertEqual(host.timers.pointee.timerCount, population + 1)
    let batches = 20
    let rounds = 2_000
    var life = UInt64.max
    var fire = UInt64.max
    var cancel = UInt64.max
    var clock: UInt64 = 1000
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = kernel.calls.call(TarwinCall.timerCreate, [0])
        guard made.status == 0 else {
          XCTFail("the pool ran out")
          return failed
        }
        let key = UInt64(round)
        clock += 10
        guard kernel.set(made.first, at: clock, port: port, key: key) == 0 else {
          XCTFail("the timer was not armed")
          return failed
        }
        host.manualClock.store(clock, ordering: .relaxed)
        kernel.context.fire(shard: 0)
        guard kernel.take(port, max: 1).first?.key == key else {
          XCTFail("the completion was lost")
          return failed
        }
        kernel.kernel.close(made.first)
      }
      life = min(life, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round)
        clock += 10
        guard kernel.set(standing, at: clock, port: port, key: key) == 0 else {
          XCTFail("the timer was not armed")
          return failed
        }
        host.manualClock.store(clock, ordering: .relaxed)
        kernel.context.fire(shard: 0)
        guard kernel.take(port, max: 1).first?.key == key else {
          XCTFail("the completion was lost")
          return failed
        }
      }
      fire = min(fire, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round)
        guard kernel.set(standing, at: clock + 1000, port: port, key: key) == 0,
          kernel.cancel(standing), kernel.take(port, max: 1).first?.key == key
        else {
          XCTFail("the cancellation was lost")
          return failed
        }
      }
      cancel = min(cancel, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0).map { $0 >= 1 << 40 }, population > 0)
    let per = Double(rounds)
    return (Double(life) / per, Double(fire) / per, Double(cancel) / per)
  }

  func testATimerCostsTheSameHoweverManyAreArmed() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelTimerSpace create+set+fire+wait+close: \(small.life) ns at 16 armed, "
        + "\(large.life) ns at 16384")
    print("KernelTimerSpace set+fire+wait: \(small.fire) ns at 16 armed, \(large.fire) ns at 16384")
    print(
      "KernelTimerSpace set+cancel+wait: \(small.cancel) ns at 16 armed, "
        + "\(large.cancel) ns at 16384")
    XCTAssertLessThan(large.life, small.life * 4)
    XCTAssertLessThan(large.fire, small.fire * 4)
    XCTAssertLessThan(large.cancel, small.cancel * 4)
  }
}
