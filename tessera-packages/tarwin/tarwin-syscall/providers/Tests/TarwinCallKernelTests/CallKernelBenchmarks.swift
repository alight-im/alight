import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Best-of-several thread-CPU time per operation, so a preempted batch on a
/// shared machine does not decide the result.
private func perOperation(_ operations: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = cpuNanoseconds()
    body()
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(operations)
}

/// The kernel object space at scale: the cost of a call on one event must
/// not grow with the number of events, handles or sleeping waits elsewhere
/// in the kernel.
final class CallKernelBenchmarks: XCTestCase {
  /// A host with `live` events already made and held by one process.
  private func populated(_ live: Int) -> (Host, UnsafeMutablePointer<ProcessCallState>) {
    let host = Host(events: live + 16, threads: 2)
    let process = host.process(handles: live * 2 + 16)
    var kernel = calls(host, process)
    for _ in 0..<live { XCTAssertEqual(kernel.call(TarwinCall.eventPairCreate, []).status, 0) }
    return (host, process)
  }

  /// Event.create and Handle.close, the pool recycling each slot through the
  /// read epoch, beside 1,000 and 100,000 other live pairs.
  func testCreateAndCloseBesideManyEventsBenchmark() {
    var costs: [Double] = []
    for live in [1_000, 100_000] {
      let (host, process) = populated(live)
      var kernel = calls(host, process)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            let made = kernel.call(TarwinCall.eventCreate, [0])
            _ = kernel.call(TarwinCall.handleClose, [made.first])
            host.space.pointee.reclaim(limit: 2)
          }
        })
      print("CallKernelBenchmarks.createAndClose beside \(live) pairs: \(costs.last!) ns per cycle")
    }
    // Generous: it holds only if the cost is flat in the number of events.
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// Object.signal then Object.wait that is already satisfied.
  func testSignalAndSatisfiedWaitBenchmark() {
    var costs: [Double] = []
    for live in [1_000, 100_000] {
      let (host, process) = populated(live)
      var kernel = calls(host, process, objectWait: true)
      let name = kernel.call(TarwinCall.eventCreate, [0]).first
      let rounds = 50_000
      costs.append(
        perOperation(rounds) {
          for round in 0..<rounds {
            let bit = UInt64(TarwinSignal.user0) << UInt64(round & 1)
            _ = kernel.call(TarwinCall.objectSignal, [name, bit, bit ^ (UInt64(TarwinSignal.user0) * 3)])
            _ = kernel.call(TarwinCall.objectWait, [name, bit, .max])
          }
        })
      print("CallKernelBenchmarks.signalAndWait beside \(live) pairs: \(costs.last!) ns per pair of calls")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// The last handle to one end of a pair closes beside many live pairs: the
  /// peer is found through the koid index, not by a walk.
  func testPeerCloseBesideManyEventsBenchmark() {
    var costs: [Double] = []
    for live in [1_000, 100_000] {
      let (host, process) = populated(live)
      var kernel = calls(host, process)
      let rounds = 10_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            let pair = kernel.call(TarwinCall.eventPairCreate, [])
            _ = kernel.call(TarwinCall.handleClose, [pair.first])
            _ = kernel.call(TarwinCall.handleClose, [pair.second])
            host.space.pointee.reclaim(limit: 2)
          }
        })
      print("CallKernelBenchmarks.peerClose beside \(live) pairs: \(costs.last!) ns per pair")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
