import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// Population scaling for memory-error termination. Every measured operation
/// is a real once-only termination of a fresh process, while `population`
/// unrelated process reporters already occupy the exception lane index. The
/// reporter lookup is hashed and cleanup touches only the process's own
/// handles, so unrelated reporter history must not change the cost.
final class MemoryErrorBenchmarks: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int, rounds: Int) -> Double {
    let total = population + rounds + 2
    let host = Host(events: 4, processes: total * 2, lanes: total * 2)
    func processWithReporter() -> (process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64) {
      let process = host.process(handles: 4)
      let thread = host.thread(in: process)
      let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      object.initialize(
        to: ObjectHeader(
          source: host.koids.pointee, ownerJob: 1, kind: TarwinKind.channel,
          maximumRights: TarwinRights.defaultCreated)!)
      let name = host.install(UnsafePointer(object), rights: TarwinRights.defaultCreated, in: process)
      _ = object.pointee.release()
      var calls = CrashReporterCalls(context: host.taskContext(process, thread: thread))
      precondition(calls.call(TarwinCall.crashSetReporter, [name]).status == 0)
      return (process, thread)
    }
    for _ in 0..<population { _ = processWithReporter() }
    let targets = (0..<rounds).map { _ in processWithReporter() }
    let machine = host.machine(0)
    let registers: [UInt64] = [1, 2, 3]
    let frames: [UInt64] = [4]

    return registers.withUnsafeBufferPointer { registerSlice in
      frames.withUnsafeBufferPointer { frameSlice in
        let start = Self.nanoseconds()
        for target in targets {
          let evidence = MemoryErrorCrashEvidence(
            threadKoid: target.thread, processKoid: target.process.pointee.koid,
            retiredPage: 0x2000_0000, registers: registerSlice, backtrace: frameSlice)!
          precondition(
            host.tasks.pointee.terminateForMemoryError(
              target.process, evidence: evidence, machine: machine))
        }
        return Double(Self.nanoseconds() - start) / Double(rounds)
      }
    }
  }

  func testMemoryErrorTerminationDoesNotScaleWithReporterPopulation() {
    let small = measure(population: 1, rounds: 32)
    let large = measure(population: 256, rounds: 32)
    print("memory-error termination: \(small) ns at 1 unrelated reporter, \(large) ns at 256")
    XCTAssertLessThan(large, small * 4)
  }
}
