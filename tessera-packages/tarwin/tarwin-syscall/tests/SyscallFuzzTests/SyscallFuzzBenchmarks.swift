import XCTest

@testable import TarwinSyscallFuzz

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

/// Scale evidence for snapshot continuity. Restoration must stay linear in
/// replayable inputs and must not scan or copy prior campaign history beyond
/// the bounded input rows themselves. This prints best-of-several thread CPU
/// cost rather than enforcing a wall-clock limit on the shared build machine.
final class SyscallFuzzBenchmarks: XCTestCase {
  func testRestoreCorpusBenchmark() {
    var inputs: [SyscallFuzzInput] = []
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    for index in 0..<2_048 {
      var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
      for byte in bytes.indices {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[byte] = UInt8(truncatingIfNeeded: state >> 56) &+ UInt8(truncatingIfNeeded: index)
      }
      inputs.append(SyscallFuzzInput(bytes: bytes))
    }

    var best = UInt64.max
    var executions = 0
    for _ in 0..<8 {
      var engine = SyscallFuzzEngine(seed: 29)
      let initialExecutions = engine.executions
      let start = cpuNanoseconds()
      engine.restoreCorpus(inputs)
      best = min(best, cpuNanoseconds() - start)
      executions = engine.executions - initialExecutions
    }
    print("SyscallFuzzBenchmarks.restoreCorpus: \(Double(best) / Double(inputs.count)) ns per input")
    XCTAssertEqual(executions, inputs.count)
  }
}
