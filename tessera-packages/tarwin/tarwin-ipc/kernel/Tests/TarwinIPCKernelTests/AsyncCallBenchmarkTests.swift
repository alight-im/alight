import Foundation
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinSyscall
import XCTest

/// One asynchronous call is a `Channel.call` with a port, the server's read
/// and write, and the `Port.wait` that collects the reply. It may not cost
/// more when tens of thousands of other channels and ports are open and
/// thousands of other calls are outstanding (Tarwin §16.4 rule 2, §16.5).
final class AsyncCallBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one call answered and collected while `population`
  /// other channels and ports stay open, each of those channels with a
  /// call outstanding: the fastest of equal batches.
  private func measure(population: Int) -> Double {
    let kernel = CallHost(
      channels: population + 4, messages: 2, ports: population + 4, portCapacity: 4,
      tables: population + 4, callsPerEnd: 2)
    let user = CallUser(kernel, kernel.host.process(handles: population * 3 + 32))
    for index in 0..<population {
      let (near, _) = user.ring.kernel.createPair()
      let other = user.createPort()
      guard user.call(near, transaction: UInt64(index + 1), port: other, key: 1) == 0 else {
        XCTFail("a call was refused")
        return .infinity
      }
    }
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    let batches = 20
    let rounds = 1_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        guard user.call(a, transaction: UInt64(round + 1), port: port, key: 9) == 0 else {
          XCTFail("the call was refused")
          return .infinity
        }
        user.serve(b)
        let waited = user.wait(port)
        guard waited.done.count == 1, waited.done[0].error == 0 else {
          XCTFail("the call was lost")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testACallCostsTheSameHoweverManyOthersAreOutstanding() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print("asynchronous call: \(small) ns among 16, \(large) ns among 16,384")
    XCTAssertLessThan(large, small * 3 + 500)
  }
}
