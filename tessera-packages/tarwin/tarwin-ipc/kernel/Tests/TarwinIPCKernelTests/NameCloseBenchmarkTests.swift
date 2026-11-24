import Foundation
import TarwinABI
import TarwinObject
import TarwinSyscall
import XCTest

/// Closing a name cancels the operations armed through it by way of the
/// port space's index of handle names. Its cost must be the same whether a
/// handful or tens of thousands of operations are armed through other
/// names (Tarwin §9.1: the operations of a name are found, never searched
/// for).
final class NameCloseBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one duplicate + arm + close + take of the Cancelled
  /// completion, and for one duplicate + close of a name nothing was armed
  /// through, while `population` operations are armed through as many other
  /// names: the fastest of equal batches, so a preemption on the shared
  /// host does not count.
  private func measure(population: Int) -> (cancel: Double, idle: Double) {
    let host = Host(
      channels: 1, events: population + 8, ports: 4, portCapacity: population + 16,
      observed: population + 8)
    var kernel = NameKernel(host, host.process(handles: population + 32))
    let crowd = kernel.port()
    for index in 0..<population {
      let event = kernel.event()
      guard kernel.observe(event, port: crowd, key: UInt64(index)) == 0 else {
        XCTFail("the pool ran out")
        return (.infinity, .infinity)
      }
    }
    let port = kernel.port()
    let event = kernel.event()
    let batches = 20
    let rounds = 500
    var cancel = UInt64.max
    var idle = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round + 1)
        let copy = kernel.duplicate(event)
        guard kernel.observe(copy, port: port, key: key) == 0 else {
          XCTFail("arming failed")
          return (.infinity, .infinity)
        }
        kernel.close(copy)
        guard let taken = kernel.take(port, max: 1).first, taken.key == key, taken.error != 0
        else {
          XCTFail("the cancellation was lost")
          return (.infinity, .infinity)
        }
      }
      cancel = min(cancel, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let copy = kernel.duplicate(event)
        kernel.close(copy)
      }
      idle = min(idle, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.observers.pointee.observedCount, population)
    let per = Double(rounds)
    return (Double(cancel) / per, Double(idle) / per)
  }

  func testAClosedNameCostsTheSameHoweverManyOperationsOtherNamesHold() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelPortSpace duplicate+arm+close+take: \(small.cancel) ns at 16 armed, \(large.cancel) ns at 16384"
    )
    print(
      "KernelPortSpace duplicate+close, nothing armed: \(small.idle) ns at 16 armed, \(large.idle) ns at 16384"
    )
    XCTAssertLessThan(large.cancel, small.cancel * 4)
    XCTAssertLessThan(large.idle, small.idle * 4)
  }
}
