import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func completionCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Performance evidence for completion exactness: validation compares fixed
/// words and never scans completions, ports or history.
final class CompletionExactnessBenchmarks: XCTestCase {
  func testCompletionValidationBenchmark() {
    let iterations = 500_000
    let errorPacked = CompletionWire.errorPacked(.notEntitled, subsystem: .kernel)
    let kindAndFlags = CompletionWire.kindAndFlags(.io)
    var exact = 0
    var best = UInt64.max
    for _ in 0..<5 {
      let start = completionCPUNanoseconds()
      for index in 0..<iterations {
        let result0 = index & 1 == 0 ? UInt64(0) : UInt64(index)
        if CompletionWire.exactnessIssue(
          kindAndFlags: kindAndFlags, errorPacked: errorPacked, errorDetail: 91,
          result0: result0) != nil
        {
          exact += 1
        }
      }
      best = min(best, completionCPUNanoseconds() - start)
    }
    print(
      "TarwinSyscallEdgeBenchmarks.completionValidation: "
        + "\(Double(best) / Double(iterations)) ns per operation")
    XCTAssertGreaterThan(exact, 0)
  }
}
