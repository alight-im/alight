import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import XCTest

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

/// The Presence calls at scale: proving and forwarding one request must not
/// cost more as the number of jobs and processes in the kernel grows.
final class PresenceBenchmarks: XCTestCase {
  /// A world with `live` more jobs under the root, each with one process.
  private func populated(_ live: Int) -> PresenceWorld {
    let world = PresenceWorld(jobs: live + 16, processes: live + 16)
    let root = world.host.install(world.host.tasks.pointee.rootJob, in: world.app)
    var kernel = taskCalls(world.host, world.app)
    var objects = calls(world.host, world.app)
    for _ in 0..<live {
      let job = kernel.call(TarwinCall.jobCreate, [root, world.host.policy()])
      XCTAssertEqual(job.status, 0)
      _ = world.host.process(handles: 2, in: world.host.object(job.first, of: world.app), threads: 1)
      _ = objects.call(TarwinCall.handleClose, [job.first])
    }
    return world
  }

  /// Grant.request for the caller itself and brokered for a helper, and
  /// Picker.present with its options.
  func testRequestsBesideManyJobsBenchmark() {
    var own: [Double] = []
    var brokered: [Double] = []
    var picker: [Double] = []
    let rounds = 20_000
    for live in [100, 20_000] {
      let world = populated(live)
      own.append(
        perOperation(rounds) {
          for _ in 0..<rounds { _ = world.grantRequest() }
        })
      brokered.append(
        perOperation(rounds) {
          for _ in 0..<rounds { _ = world.grantRequest(forProcess: world.helper) }
        })
      let arguments = world.picker(forProcess: world.helper, start: world.node, name: (world.text, 12))
      picker.append(
        perOperation(rounds) {
          for _ in 0..<rounds { _ = world.call(TarwinCall.pickerPresent, arguments) }
        })
      XCTAssertEqual(world.host.forwardedPresence().count, rounds * 15)
      print(
        "PresenceBenchmarks beside \(live) jobs: Grant.request \(own.last!) ns, "
          + "brokered \(brokered.last!) ns, Picker.present \(picker.last!) ns")
    }
    XCTAssertLessThan(own[1], own[0] * 4)
    XCTAssertLessThan(brokered[1], brokered[0] * 4)
    XCTAssertLessThan(picker[1], picker[0] * 4)
  }
}
