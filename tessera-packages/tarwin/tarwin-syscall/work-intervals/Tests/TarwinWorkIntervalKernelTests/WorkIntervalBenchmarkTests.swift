import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// A work-interval call resolves one handle, finds the object by address
/// and the thread through the open-addressed index; charging one accounting
/// slice touches that one interval. None of it may cost more when thousands
/// of other intervals and members exist.
final class WorkIntervalBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one interval's create + join + begin + charge +
  /// complete + leave + close + reclaim, and for one scheduler charge on a
  /// standing interval, while `population` other intervals each have a
  /// member. The fastest of equal batches is used so a preemption of the
  /// shared host does not count.
  private func measure(population: Int) -> (life: Double, charge: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(intervals: population + 16, membersPerInterval: 4, threads: 16)
    var client = Client(host, handles: population * 2 + 128)
    for index in 0..<population {
      let thread = client.thread()
      let interval = client.create().first
      guard interval != 0, client.join(interval, thread.name) == 0 else {
        XCTFail("the standing population could not be built: \(index)")
        return failed
      }
    }
    let worker = client.thread()
    let standingWorker = client.thread()
    let standing = client.create().first
    guard client.join(standing, standingWorker.name) == 0 else {
      XCTFail("the standing interval could not be joined")
      return failed
    }
    let standingEpoch = client.begin(standing, start: host.clock, deadline: host.clock + 1_000_000).first
    guard standingEpoch != 0 else {
      XCTFail("the standing interval could not begin")
      return failed
    }

    let batches = 10
    let rounds = 200
    var life = UInt64.max
    var charge = UInt64.max
    var chargedTotal: UInt64 = 0
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = client.create()
        guard made.status == 0 else {
          XCTFail("an interval could not be created")
          return failed
        }
        let interval = made.first
        guard client.join(interval, worker.name) == 0 else {
          XCTFail("the worker could not join")
          return failed
        }
        let begun = client.begin(interval, start: host.clock, deadline: host.clock + 1_000)
        guard begun.status == 0 else {
          XCTFail("the interval could not begin")
          return failed
        }
        _ = host.charge(thread: worker.koid, from: host.clock, to: host.clock + 10)
        host.clock += 20
        guard client.complete(interval, epoch: begun.first) == 0,
          client.leave(interval, worker.name) == 0
        else {
          XCTFail("the interval could not finish")
          return failed
        }
        client.close(interval)
        host.settle()
      }
      life = min(life, Self.nanoseconds() - start)

      start = Self.nanoseconds()
      for _ in 0..<rounds {
        host.clock += 2
        if host.charge(thread: standingWorker.koid, from: host.clock - 2, to: host.clock).charged {
          chargedTotal += 1
        }
      }
      charge = min(charge, Self.nanoseconds() - start)
    }
    XCTAssertGreaterThan(chargedTotal, 0)
    print(
      "work-intervals \(population): life \(Double(life) / Double(rounds)) ns, "
        + "charge \(Double(charge) / Double(rounds)) ns")
    return (Double(life) / Double(rounds), Double(charge) / Double(rounds))
  }

  func testOperationsCostTheSameAmongThousandsOfIntervals() {
    let few = measure(population: 16)
    let many = measure(population: 4_096)
    // Constant work: hundreds of times the intervals may cost cache misses,
    // never a multiple of the work.
    XCTAssertLessThan(many.life, few.life * 4 + 1_000)
    XCTAssertLessThan(many.charge, few.charge * 4 + 1_000)
  }
}
