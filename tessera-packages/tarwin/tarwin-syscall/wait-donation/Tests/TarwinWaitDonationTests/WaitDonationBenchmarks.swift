import TarwinSched
import TarwinSync
import XCTest

@testable import TarwinWaitDonation

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private func perOperation(_ operations: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = cpuNanoseconds()
    body()
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(operations)
}

/// Donation at scale: a wait that lends, and the wake that takes the loan
/// back, must not cost more as the number of other standing waits grows.
final class WaitDonationBenchmarks: XCTestCase {
  /// A rig in which `standing` unrelated pairs of threads wait on each other
  /// through the graph, and three more threads (the last three identifiers)
  /// are free to wait.
  private func populated(_ standing: Int) -> (Rig, Ledger, UInt64) {
    let rig = Rig(threads: standing + 8, buckets: 1024)
    let ledger = Ledger(threads: 2 * standing + 8, qos: SchedClass.normal)
    for pair in 1...standing {
      XCTAssertTrue(
        rig.donation.begin(
          .mutex, waiter: UInt64(pair), owner: UInt64(standing + pair), scheduler: ledger))
    }
    return (rig, ledger, UInt64(2 * standing + 1))
  }

  /// Sync.wait32 on an owned word and the Sync.wake that ends it, with the
  /// owner itself waiting on a third thread: two threads are raised and
  /// lowered per cycle.
  func testWaitAndWakeBesideManyStandingWaitsBenchmark() {
    var costs: [Double] = []
    for standing in [1_000, 200_000] {
      let (rig, ledger, first) = populated(standing)
      let (waiter, owner, holder) = (first, first + 1, first + 2)
      ledger.classes[Int(waiter)] = SchedClass.interactive
      XCTAssertTrue(rig.donation.begin(.mutex, waiter: owner, owner: holder, scheduler: ledger))
      let word = Rig.word(7)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            rig.wait(waiter, slot: 0, on: word, owner: owner, ledger)
            _ = rig.wake(word, 1, by: owner, ledger)
          }
        })
      XCTAssertEqual(ledger.lent[Int(holder)], 0)
      rig.wait(waiter, slot: 0, on: word, owner: owner, ledger)
      XCTAssertEqual(ledger.lent[Int(holder)], SchedClass.interactive)
      print("WaitDonationBenchmarks.waitAndWake beside \(standing) waits: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// A thread whose class changes while it waits: the new class reaches its
  /// owner.
  func testClassChangeBesideManyStandingWaitsBenchmark() {
    var costs: [Double] = []
    for standing in [1_000, 200_000] {
      let (rig, ledger, first) = populated(standing)
      let (waiter, owner) = (first, first + 1)
      rig.wait(waiter, slot: 0, on: Rig.word(7), owner: owner, ledger)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for round in 0..<rounds {
            ledger.classes[Int(waiter)] =
              round & 1 == 0 ? SchedClass.interactive : SchedClass.background
            rig.donation.classChanged(of: waiter, scheduler: ledger)
          }
        })
      XCTAssertEqual(ledger.lent[Int(owner)], 0)
      print("WaitDonationBenchmarks.classChange beside \(standing) waits: \(costs.last!) ns per change")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
