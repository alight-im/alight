import Foundation
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinSyscall
import XCTest

/// One message through a port's rings is two records written by the
/// process (a write and a read), one `Port.enter` and two records read
/// back. It may not cost more when tens of thousands of other channels and
/// ports are open (Tarwin §10.5, §16.1, §16.3).
final class RingChannelBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one 64-byte message written and read through the ring
  /// while `population` other channels and as many other ports stay open:
  /// the fastest of equal batches.
  private func measure(population: Int) -> Double {
    let host = Host(
      channels: population + 4, messages: 2, queueBytes: 128, ports: population + 4,
      portCapacity: 4)
    let process = host.process(handles: population * 3 + 32)
    let user = ChannelRingUser(host, process)
    for _ in 0..<population {
      _ = user.kernel.createPair()
      _ = user.ports.create()
    }
    let (a, b) = user.kernel.createPair()
    user.store((0..<64).map { UInt8($0) })
    let batches = 20
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        user.write(key: UInt64(round), a, count: 64)
        user.read(key: UInt64(round), b, offset: 1536, capacity: 64)
        guard user.enter() == 0 else {
          XCTFail("the message was lost")
          return .infinity
        }
        let done = user.completions()
        guard done.count == 2, done[0].error == 0, done[1].result0 == 64 else {
          XCTFail("the message was lost")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testARingMessageCostsTheSameHoweverManyChannelsAreOpen() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelRingPortContext ring write+read+enter: \(small) ns at 16 open, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }
}
