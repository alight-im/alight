import TarwinSyscallEdge
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func exceptionCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Performance evidence for route evaluation: each evaluation visits only
/// lanes up to the answer and never scans other processes, jobs or history.
final class ExceptionEdgeBenchmarks: XCTestCase {
  func testRouteEvaluationBenchmark() {
    let iterations = 100_000
    let route = canonicalExceptionRoute(ancestorJobCount: 8)
    let events: [ExceptionLaneEvent] = [
      .noHandler, .answerUnhandled, .noHandler, .offerFailed,
      .answerUnhandled, .noHandler, .answerUnhandled, .noHandler,
      .answerUnhandled, .answerUnhandled,
    ]
    var unhandled = 0
    var best = UInt64.max
    for _ in 0..<5 {
      let start = exceptionCPUNanoseconds()
      for _ in 0..<iterations {
        if evaluateExceptionRoute(route: route, events: events).outcome
          == .processTerminatedUnhandled
        {
          unhandled += 1
        }
      }
      best = min(best, exceptionCPUNanoseconds() - start)
    }
    print(
      "TarwinSyscallEdgeBenchmarks.exceptionRouteEvaluation: "
        + "\(Double(best) / Double(iterations)) ns per operation")
    XCTAssertEqual(unhandled, iterations * 5)
  }
}
