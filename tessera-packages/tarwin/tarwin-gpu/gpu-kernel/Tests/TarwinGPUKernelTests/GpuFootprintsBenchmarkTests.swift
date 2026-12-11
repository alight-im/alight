import Foundation
import TarwinGPUKernel
import TarwinObject
import XCTest

/// A charge finds the process's record by its header's address and publishes
/// its complete GPU term through the lifecycle edge; it may not cost more
/// when thousands of other processes have GPU memory (Tarwin §22.1 rule 2:
/// the charge is made on every allocation a driver attributes).
final class GpuFootprintsBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one charge + release of a process with no record (the
  /// record is made and freed), for one of a process whose record stands,
  /// and for one change of the memory package's term, while `population`
  /// other processes each have a footprint: the fastest of equal batches.
  private func measure(population: Int) -> (fresh: Double, standing: Double, memory: Double) {
    let host = Host(slots: 2, processes: population + 4)
    let ledger = host.footprints
    let machine = host.bootMachine
    for index in 0..<population {
      let header = host.process(handles: 1).pointee.header
      guard ledger.pointee.charge(
        client: header, bytes: UInt64(index + 1) * 4096, publisher: machine) == .charged,
        host.setMemoryBytes(of: header, to: 8192)
      else {
        XCTFail("the standing footprint failed")
        return (.infinity, .infinity, .infinity)
      }
    }
    let fresh = host.process(handles: 1).pointee.header
    let standing = host.process(handles: 1).pointee.header
    XCTAssertEqual(
      ledger.pointee.charge(client: standing, bytes: 4096, publisher: machine), .charged)
    let batches = 12
    let rounds = 2_000
    var best: (UInt64, UInt64, UInt64) = (.max, .max, .max)
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard ledger.pointee.charge(client: fresh, bytes: 4096, publisher: machine) == .charged else {
          XCTFail("the charge failed")
          break
        }
        ledger.pointee.release(client: fresh, bytes: 4096, publisher: machine)
      }
      best.0 = min(best.0, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard ledger.pointee.charge(client: standing, bytes: 4096, publisher: machine) == .charged else {
          XCTFail("the charge failed")
          break
        }
        ledger.pointee.release(client: standing, bytes: 4096, publisher: machine)
      }
      best.1 = min(best.1, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        guard host.setMemoryBytes(of: standing, to: UInt64(round & 7) * 4096) else {
          XCTFail("the memory term failed")
          break
        }
      }
      best.2 = min(best.2, Self.nanoseconds() - start)
    }
    XCTAssertEqual(ledger.pointee.recordCount, population + 1)
    let per = Double(rounds)
    return (Double(best.0) / per, Double(best.1) / per, Double(best.2) / per)
  }

  func testAChargeCostsTheSameHoweverManyProcessesHaveAFootprint() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print(
      "KernelGpuFootprints charge+release, new record: \(small.fresh) ns at 16 processes, \(large.fresh) ns at 4000"
    )
    print(
      "KernelGpuFootprints charge+release, standing record: \(small.standing) ns at 16 processes, \(large.standing) ns at 4000"
    )
    print(
      "KernelGpuFootprints memory term: \(small.memory) ns at 16 processes, \(large.memory) ns at 4000"
    )
    XCTAssertLessThan(large.fresh, small.fresh * 4)
    XCTAssertLessThan(large.standing, small.standing * 4)
    XCTAssertLessThan(large.memory, small.memory * 4)
  }
}
