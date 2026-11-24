import Foundation
import TarwinABI
import TarwinIPC
import TarwinObject
import TarwinSyscall
import XCTest

/// A signal wait or a timer written to a port's submission ring is armed by
/// the turn that carries it, in the observer list of its object or the
/// shard of its timer. Neither the arming, the completion into the ring nor
/// the replacement of an arming on another port may cost more when tens of
/// thousands of other objects are observed and other timers armed (Tarwin
/// §10.5, §9.6, §17.2).
final class RingObjectBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one ring wait + signal + completion, one ring timer +
  /// fire + completion, and one ring timer that replaces an arming on
  /// another port, while `population` other events are observed and
  /// `population` other timers are armed in the one shard: the fastest of
  /// equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (wait: Double, timer: Double, replace: Double) {
    let failed = (Double.infinity, Double.infinity, Double.infinity)
    let host = Host(
      channels: 1, events: population + 8, ports: 4, portCapacity: population * 2 + 16,
      observed: population + 8, timers: population + 8, timerShards: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host, handles: population * 2 + 32)
    let crowd = ring.observers.port()
    let signal = TarwinSignal.user0
    for index in 0..<population {
      let event = ring.observers.event()
      let timer = ring.timers.timer()
      let far = UInt64(1 << 40) + UInt64((index &* 7919) % 100_003)
      guard ring.observers.observe(event, signal, .once, port: crowd, key: far) == 0,
        ring.timers.set(timer, at: far, port: crowd, key: far) == 0
      else {
        XCTFail("the population could not be armed")
        return failed
      }
    }
    let event = ring.observers.event()
    let timer = ring.timers.timer()
    let batches = 20
    let rounds = 1_000
    var wait = UInt64.max
    var timed = UInt64.max
    var replace = UInt64.max
    var clock: UInt64 = 1000
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round + 1)
        ring.wait(event, mask: signal, .once, key: key)
        ring.enter()
        ring.observers.signal(event, set: signal)
        ring.observers.signal(event, clear: signal)
        guard ring.completions().first?.key == key else {
          XCTFail("the wait's completion was lost")
          return failed
        }
      }
      wait = min(wait, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round + 1)
        clock += 10
        ring.set(timer, at: clock, key: key)
        ring.enter()
        host.manualClock.store(clock, ordering: .relaxed)
        ring.timers.context.fire(shard: 0)
        guard ring.completions().first?.key == key else {
          XCTFail("the timer's completion was lost")
          return failed
        }
      }
      timed = min(timed, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round + 1)
        clock += 10
        guard ring.timers.set(timer, at: clock + 1000, port: crowd, key: key) == 0 else {
          XCTFail("the timer was not armed on the other port")
          return failed
        }
        ring.set(timer, at: clock, key: key)
        // The turn that hands the other arming over, then the one that arms.
        ring.enter()
        ring.enter()
        host.manualClock.store(clock, ordering: .relaxed)
        ring.timers.context.fire(shard: 0)
        guard ring.completions().first?.key == key,
          ring.timers.take(crowd, max: 1).first?.key == key
        else {
          XCTFail("the replacement was lost")
          return failed
        }
      }
      replace = min(replace, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.observers.pointee.observedCount, population)
    let per = Double(rounds)
    return (Double(wait) / per, Double(timed) / per, Double(replace) / per)
  }

  func testARingWaitOrTimerCostsTheSameHoweverManyAreArmed() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelRingSignals wait+signal+completion: \(small.wait) ns at 16 armed, "
        + "\(large.wait) ns at 16384")
    print(
      "KernelRingTimers set+fire+completion: \(small.timer) ns at 16 armed, "
        + "\(large.timer) ns at 16384")
    print(
      "KernelRingTimers replace an arming on another port: \(small.replace) ns at 16 armed, "
        + "\(large.replace) ns at 16384")
    XCTAssertLessThan(large.wait, small.wait * 4)
    XCTAssertLessThan(large.timer, small.timer * 4)
    XCTAssertLessThan(large.replace, small.replace * 4)
  }
}
