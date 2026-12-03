import TarwinGPUDonation
import TarwinSched
import TarwinSync
import TarwinWaitDonation
import XCTest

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

/// Fence donation at scale: a wait that begins and ends, and a completion
/// thread that comes and goes, must not cost more as the number of other
/// devices, fences with waiters and registered threads grows.
final class FenceDonationBenchmarks: XCTestCase {
  /// `standing` other device groups, each with two registered threads and
  /// four fences that lend.
  private func populated(_ standing: Int) -> (Rig, Ledger) {
    let threads = 2 * standing + 16
    let rig = Rig(
      threads: threads, fences: 4 * standing + 16, groups: standing + 4,
      workers: 2 * standing + 16)
    let ledger = Ledger(threads: threads, qos: SchedClass.utility)
    for group in 1...standing {
      rig.add(UInt64(2 * group - 1), group: UInt64(1_000_000 + group), ledger)
      rig.add(UInt64(2 * group), group: UInt64(1_000_000 + group), ledger)
      for fence in 0..<4 {
        rig.donate(
          UInt64(4 * group + fence), group: UInt64(1_000_000 + group), SchedClass.normal, ledger)
      }
    }
    XCTAssertEqual(rig.fences.dropped, 0)
    return (rig, ledger)
  }

  /// Fence.wait by an interactive client and the signal that ends it, on a
  /// device with two completion threads: both are raised and lowered.
  func testWaitAndSignalBesideManyDevicesBenchmark() {
    var costs: [Double] = []
    for standing in [64, 16_384] {
      let (rig, ledger) = populated(standing)
      let first = UInt64(2 * standing + 1)
      rig.add(first, group: 7, ledger)
      rig.add(first + 1, group: 7, ledger)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            rig.donate(1, group: 7, SchedClass.interactive, ledger)
            rig.donate(1, group: 7, 0, ledger)
          }
        })
      XCTAssertEqual(ledger.lent[Int(first)], 0)
      rig.donate(1, group: 7, SchedClass.interactive, ledger)
      XCTAssertEqual(ledger.lent[Int(first + 1)], SchedClass.interactive)
      print("FenceDonationBenchmarks.waitAndSignal beside \(standing) devices: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// A wait that does not move its device's floor touches no thread.
  func testAWaitBelowTheFloorReachesNoThreadBenchmark() {
    var costs: [Double] = []
    for standing in [64, 16_384] {
      let (rig, ledger) = populated(standing)
      let first = UInt64(2 * standing + 1)
      rig.add(first, group: 7, ledger)
      rig.donate(1, group: 7, SchedClass.interactive, ledger)
      let before = ledger.lendCalls
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            rig.donate(2, group: 7, SchedClass.normal, ledger)
            rig.donate(2, group: 7, 0, ledger)
          }
        })
      XCTAssertEqual(ledger.lendCalls, before)
      print("FenceDonationBenchmarks.belowFloor beside \(standing) devices: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// A completion thread registered and removed while its device's fences
  /// lend.
  func testRegistrationBesideManyDevicesBenchmark() {
    var costs: [Double] = []
    for standing in [64, 16_384] {
      let (rig, ledger) = populated(standing)
      let thread = UInt64(2 * standing + 1)
      rig.donate(1, group: 7, SchedClass.interactive, ledger)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            rig.add(thread, group: 7, ledger)
            rig.remove(thread, ledger)
          }
        })
      XCTAssertEqual(ledger.lent[Int(thread)], 0)
      print("FenceDonationBenchmarks.registration beside \(standing) devices: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
