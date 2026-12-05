#if os(macOS)
import TarwinArchHosted
import XCTest

/// Benchmarks XNU work interval progress reporting beside unrelated live
/// workgroups. The scheduler can report every repeating frame through this
/// path, so its cost must not scan the process's other workgroups.
final class HostWorkIntervalBenchmarks: XCTestCase {
  private func nanosPerOperation(_ iterations: Int, _ body: () throws -> Void) rethrows -> Double {
    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let start = clock.monotonicNanos()
      for _ in 0..<iterations { try body() }
      best = min(best, Double(clock.monotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  func testProgressReportingDoesNotGrowWithExistingIntervals() throws {
    let clock = HostClock()
    func measure(existingCount: Int) throws -> Double {
      var existing: [HostWorkInterval] = []
      for index in 0..<existingCount {
        existing.append(try HostWorkInterval(name: "tarwin.benchmark.existing.\(index)"))
      }
      defer { existing.removeAll() }
      let interval = try HostWorkInterval(name: "tarwin.benchmark.interval")
      return try interval.withMembership {
        try nanosPerOperation(200) {
          let start = clock.absoluteNanos()
          try interval.start(startNanos: start, deadlineNanos: start + 1_000_000)
          try interval.update(deadlineNanos: start + 2_000_000)
          try interval.finish()
        }
      }
    }
    let small = try measure(existingCount: 4)
    let large = try measure(existingCount: 64)
    print("benchmark work interval start+update+finish: small \(Int(small)) ns/op, beside live intervals \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 5_000, "work interval progress reporting follows unrelated live workgroups")
    XCTAssertLessThan(small, 100_000, "work interval progress reporting regressed beyond scheduling noise")
  }
}
#endif
