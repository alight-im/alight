import Foundation
import TarwinCounterKernel
import TarwinCounters
import TarwinTrace
import XCTest

/// The counter interrupt is part of the kernel's hard-latency path. Its cost
/// must stay flat as the machine accumulates performance-session history and
/// population: token lookup is direct arithmetic, never a scan.
final class CounterInterruptBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func membership(_ scope: CounterScope, _ target: UInt64, _ actual: UInt64) -> Bool {
    scope == .system || target == actual
  }

  /// Nanoseconds per stored overflow sample at `population` standing
  /// sessions. A measurement batch is below one ring's capacity; draining is
  /// outside the measured region so consumer cost does not hide producer cost.
  private func measure(population: Int) -> Double {
    let host = Host(sessions: population + 8, started: 65_536, cpuCount: 1)
    var client = Client(host, handles: population * 2 + 64)
    let quiet = CounterSelection(event: .instructions)!
    for index in 0..<population {
      let thread = client.thread()
      let made = client.create(scope: 1, target: thread.name)
      guard made.status == 0, client.start(made.first, quiet) == 0 else {
        XCTFail("the standing population could not be built: \(index)")
        return .infinity
      }
    }
    let thread = client.thread()
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let sampling = CounterSelection(event: .instructions, period: 4096)!
    let made = client.create(
      scope: 1 | PerformanceSessionCreateFlags.sampleRing, target: thread.name)
    guard made.status == 0, client.start(made.first, sampling) == 0,
      var service = PerformanceSampleServiceRing(mapping: host.sampleRingRegions[0])
    else {
      XCTFail("the sampling session could not be built")
      return .infinity
    }

    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 64)
    defer { scratch.deallocate() }
    let batches = 10
    let rounds = 64
    var best = UInt64.max
    var accepted: UInt64 = 0
    for batch in 0..<batches {
      let began = Self.nanoseconds()
      for round in 0..<rounds {
        host.units[0].overflowPending = 1
        let report = performanceCounterOverflow(
          machine: host.machine(), space: UnsafePointer(host.counters), cpu: 0,
          monotonicNanos: UInt64(batch * rounds + round + 1), target: thread.koid,
          interruptedPC: 0x5000, framePointer: true, shadowStack: false, firstFrame: 0,
          targetInScope: membership,
          frameStep: { _ in nil }, shadowPC: { _ in nil }, scratch: scratch)
        guard report.stored == 1 else {
          XCTFail("an overflow sample did not reach the transport: \(report)")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - began)
      while true {
        let result = service.step { _, _ in
          accepted += 1
          return true
        }
        if result != .progress { break }
      }
    }
    XCTAssertEqual(accepted, UInt64(batches * rounds))
    let each = Double(best) / Double(rounds)
    print("counter overflow population \(population): \(each) ns/sample")
    return each
  }

  func testOverflowInterruptCostIsFlatAcrossSessionPopulation() {
    let few = measure(population: 16)
    let many = measure(population: 1_024)
    // Cache effects are legitimate on a shared host; population-dependent
    // scans are not. The bound distinguishes the two orders of magnitude.
    XCTAssertLessThan(many, few * 4 + 500)
  }
}
