import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// Channel.create, a write, a read and the two closes go through the channel
/// space on every call. Their cost must be the same whether a handful or
/// tens of thousands of other channels are open (Tarwin §16.1: nothing
/// scans the pool).
final class ChannelSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one create + write + read + close of both ends while
  /// `population` other channels stay open: the fastest of equal batches, so
  /// a preemption on the shared host does not count.
  private func measure(population: Int) -> Double {
    let host = Host(channels: population + 64, messages: 2, queueBytes: 64)
    var kernel = Kernel(host, host.process(handles: population * 2 + 16))
    for _ in 0..<population { _ = kernel.createPair() }
    XCTAssertEqual(host.channels.pointee.channelCount, population)
    let batches = 20
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = kernel.call(TarwinCall.channelCreate, [])
        guard made.status == 0 else {
          XCTFail("the pool ran out")
          return .infinity
        }
        let mark = UInt8(truncatingIfNeeded: round)
        guard kernel.send(made.first, [mark]).status == 0, kernel.take(made.second).bytes == [mark]
        else {
          XCTFail("the message was lost")
          return .infinity
        }
        kernel.close(made.first)
        kernel.close(made.second)
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.channels.pointee.channelCount, population)
    XCTAssertEqual(host.channels.pointee.pendingCount, 0)
    return Double(best) / Double(rounds)
  }

  func testAChannelsLifeCostsTheSameHoweverManyAreOpen() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print("KernelChannelSpace create+write+read+close: \(small) ns at 16 open, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }
}
