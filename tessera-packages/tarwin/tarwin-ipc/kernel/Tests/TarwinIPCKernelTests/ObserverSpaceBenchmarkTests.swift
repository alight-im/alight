import Foundation
import TarwinABI
import TarwinObject
import TarwinSyscall
import XCTest

/// Arming an observer, the signal change that fires it and the delivery to
/// its port all go through the observer space. Their cost must be the same
/// whether a handful or tens of thousands of other objects are observed
/// (Tarwin §9.6: observers are found from their object, never by a scan).
final class ObserverSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one arm + signal + deliver + take of a one-shot
  /// observer, for one signal change on an object nobody observes, and for
  /// one report-and-take of a standing repeating observer, while
  /// `population` other objects each have an armed observer: the fastest of
  /// equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (cycle: Double, unobserved: Double, standing: Double) {
    let host = Host(
      channels: 1, events: population + 8, ports: 4, portCapacity: population + 16,
      observed: population + 8)
    var kernel = ObserverKernel(host, host.process(handles: population + 32))
    let crowd = kernel.port()
    let signal = TarwinSignal.user0
    for index in 0..<population {
      let event = kernel.event()
      guard kernel.observe(event, signal, .once, port: crowd, key: UInt64(index)) == 0 else {
        XCTFail("the pool ran out")
        return (.infinity, .infinity, .infinity)
      }
    }
    XCTAssertEqual(host.observers.pointee.observedCount, population)
    let port = kernel.port()
    let event = kernel.event()
    let plain = kernel.event()
    let repeated = kernel.event()
    XCTAssertEqual(kernel.observe(repeated, signal, .repeating, port: port, key: 1), 0)
    kernel.signal(repeated, set: signal)
    let batches = 20
    let rounds = 1_000
    var cycle = UInt64.max
    var unobserved = UInt64.max
    var standing = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round + 2)
        guard kernel.observe(event, signal, .once, port: port, key: key) == 0 else {
          XCTFail("arming failed")
          return (.infinity, .infinity, .infinity)
        }
        kernel.signal(event, set: signal)
        kernel.signal(event, clear: signal)
        // The one-shot completion and the standing observer's report.
        guard kernel.take(port, max: 2).contains(where: { $0.key == key }) else {
          XCTFail("the completion was lost")
          return (.infinity, .infinity, .infinity)
        }
      }
      cycle = min(cycle, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        kernel.signal(plain, set: signal)
        kernel.signal(plain, clear: signal)
      }
      unobserved = min(unobserved, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard kernel.take(port, max: 1).first?.key == 1 else {
          XCTFail("the repeating observer fell silent")
          return (.infinity, .infinity, .infinity)
        }
      }
      standing = min(standing, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.observers.pointee.observedCount, population + 1)
    let per = Double(rounds)
    return (Double(cycle) / per, Double(unobserved) / per, Double(standing) / per)
  }

  func testAnObserverCostsTheSameHoweverManyObjectsAreObserved() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelObserverSpace arm+signal+deliver: \(small.cycle) ns at 16 observed, \(large.cycle) ns at 16384"
    )
    print(
      "KernelObserverSpace unobserved signal+clear: \(small.unobserved) ns at 16 observed, \(large.unobserved) ns at 16384"
    )
    print(
      "KernelObserverSpace repeating report+take: \(small.standing) ns at 16 observed, \(large.standing) ns at 16384"
    )
    XCTAssertLessThan(large.cycle, small.cycle * 4)
    XCTAssertLessThan(large.unobserved, small.unobserved * 4)
    XCTAssertLessThan(large.standing, small.standing * 4)
  }
}
