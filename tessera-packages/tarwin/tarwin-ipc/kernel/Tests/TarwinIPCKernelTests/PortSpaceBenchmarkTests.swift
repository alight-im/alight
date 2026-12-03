import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// Port.create, a post, a wait and the close go through the port space on
/// every call. Their cost must be the same whether a handful or tens of
/// thousands of other ports are open (Tarwin §16.2: nothing scans the pool).
final class PortSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one create + post + wait + close, and for one post +
  /// wait on a port that stays open, while `population` other ports stay
  /// open: the fastest of equal batches, so a preemption on the shared host
  /// does not count.
  private func measure(population: Int) -> (life: Double, exchange: Double) {
    let host = Host(channels: 1, ports: population + 64, portCapacity: 4)
    var kernel = PortKernel(host, host.process(handles: population + 16))
    for _ in 0..<population { _ = kernel.create() }
    let standing = kernel.create()
    XCTAssertEqual(host.ports.pointee.portCount, population + 1)
    let batches = 20
    let rounds = 2_000
    var life = UInt64.max
    var exchange = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = kernel.call(TarwinCall.portCreate, [0])
        guard made.status == 0 else {
          XCTFail("the pool ran out")
          return (.infinity, .infinity)
        }
        let key = UInt64(round)
        guard kernel.post(made.first, key: key) == 0,
          kernel.take(made.first).packets.first?.key == key
        else {
          XCTFail("the completion was lost")
          return (.infinity, .infinity)
        }
        kernel.close(made.first)
      }
      life = min(life, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = UInt64(round)
        guard kernel.post(standing, key: key) == 0,
          kernel.take(standing).packets.first?.key == key
        else {
          XCTFail("the completion was lost")
          return (.infinity, .infinity)
        }
      }
      exchange = min(exchange, Self.nanoseconds() - start)
    }
    return (Double(life) / Double(rounds), Double(exchange) / Double(rounds))
  }

  func testAPortCostsTheSameHoweverManyAreOpen() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelPortSpace create+post+wait+close: \(small.life) ns at 16 open, \(large.life) ns at 16384"
    )
    print("KernelPortSpace post+wait: \(small.exchange) ns at 16 open, \(large.exchange) ns at 16384")
    XCTAssertLessThan(large.life, small.life * 4)
    XCTAssertLessThan(large.exchange, small.exchange * 4)
  }
}
