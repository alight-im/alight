import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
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

/// Exception delivery at scale (Tarwin §11.4): a fault must not cost more as
/// the number of other lanes with handlers in the kernel grows.
final class ExceptionBenchmarks: XCTestCase {
  /// A fault that walks its whole route (thread, process, job, root job,
  /// system) and is resumed by the last lane, beside `live` other jobs that
  /// each have a handler; and a lane bound and unbound beside them.
  func testFaultAndLaneBindingBesideManyLanesBenchmark() {
    var faults: [Double] = []
    var bindings: [Double] = []
    for live in [100, 20_000] {
      let host = Host(events: 4, threads: 2, jobs: live + 16, processes: 16, lanes: live + 16)
      let launcher = host.process(handles: live + 64)
      let root = host.install(host.tasks.pointee.rootJob, in: launcher)
      var kernel = taskCalls(host, launcher)
      let exceptions = host.exceptions!
      let machine = host.machine(0)
      func bind(_ lane: ExceptionLane) -> UInt64 {
        let handler = host.handlerObject()
        XCTAssertEqual(
          exceptions.pointee.bind(lane, to: UnsafePointer(handler), machine: machine), .bound)
        _ = handler.pointee.release()
        return handler.pointee.koid
      }
      for _ in 0..<live {
        let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
        XCTAssertEqual(job.status, 0)
        _ = bind(.job(host.object(job.first, of: launcher)))
      }
      let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      let jobObject = host.object(job.first, of: launcher)
      let process = host.process(handles: 2, in: jobObject, threads: 1)
      let thread = host.thread(in: process)
      _ = bind(.thread(host.threadObject(thread)))
      _ = bind(.process(process.pointee.header))
      _ = bind(.job(jobObject))
      _ = bind(.job(host.tasks.pointee.rootJob))
      let last = bind(.system)
      host.onOffer = { _, exchange, handler in
        exceptions.pointee.answer(
          thread: thread, exchange: exchange, handler: handler,
          response: handler == last ? .resumeThread : .unhandled, machine: machine)
        return true
      }
      let rounds = 2_000
      faults.append(
        perOperation(rounds) {
          for _ in 0..<rounds { _ = host.fault(process, thread: thread, slot: 1) }
        })
      XCTAssertEqual(host.exceptionEvents().offers.suffix(5).map(\.handler).last, last)
      host.resetExceptionEvents()
      let spare = host.handlerObject()
      let other = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      let otherObject = host.object(other.first, of: launcher)
      bindings.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            _ = exceptions.pointee.bind(.job(otherObject), to: UnsafePointer(spare), machine: machine)
            exceptions.pointee.unbind(.job(otherObject), machine: machine)
          }
        })
      print(
        "ExceptionBenchmarks beside \(live) lanes: fault \(faults.last!) ns, bind+unbind \(bindings.last!) ns"
      )
    }
    XCTAssertLessThan(faults[1], faults[0] * 4)
    XCTAssertLessThan(bindings[1], bindings[0] * 4)
  }
}

/// `Crash.setReporter` at scale (LibTessera 20.2): registering a reporter
/// must not cost more as the number of other processes with one grows.
final class CrashReporterBenchmarks: XCTestCase {
  /// A process replaces its reporter beside `live` other processes that each
  /// have one.
  func testRegistrationBesideManyReportersBenchmark() {
    var registrations: [Double] = []
    for live in [100, 20_000] {
      let host = Host(events: 4, threads: 2, processes: live + 16, lanes: live + 16)
      let exceptions = host.exceptions!
      let machine = host.machine(0)
      for _ in 0..<live {
        let other = host.process(handles: 1, threads: 1)
        let channel = host.handlerObject()
        XCTAssertEqual(
          exceptions.pointee.bindReporter(
            ofProcess: other.pointee.header, to: UnsafePointer(channel), machine: machine), .bound)
        _ = channel.pointee.release()
      }
      let process = host.process(handles: 4, threads: 1)
      let thread = host.thread(in: process)
      let first = host.install(UnsafePointer(host.handlerObject()), in: process)
      let second = host.install(UnsafePointer(host.handlerObject()), in: process)
      var calls = CrashReporterCalls(context: host.taskContext(process, thread: thread))
      XCTAssertEqual(calls.call(TarwinCall.crashSetReporter, [first]).status, 0)
      let rounds = 2_000
      registrations.append(
        perOperation(rounds * 2) {
          for _ in 0..<rounds {
            _ = calls.call(TarwinCall.crashSetReporter, [second])
            _ = calls.call(TarwinCall.crashSetReporter, [first])
          }
        })
      XCTAssertEqual(exceptions.pointee.laneCount, live + 1)
      print("CrashReporterBenchmarks beside \(live) reporters: register \(registrations.last!) ns")
    }
    XCTAssertLessThan(registrations[1], registrations[0] * 4)
  }
}

/// `Debug.isAttached` at scale: the answer must not cost more as the number
/// of handlers other threads and processes have grows.
final class DebugBreakBenchmarks: XCTestCase {
  func testIsAttachedBesideManyLanesBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let host = Host(events: 4, threads: 2, processes: live + 16, lanes: live + 16)
      let exceptions = host.exceptions!
      let machine = host.machine(0)
      for _ in 0..<live {
        let other = host.process(handles: 1, threads: 1)
        let channel = host.handlerObject()
        XCTAssertEqual(
          exceptions.pointee.bind(
            .process(other.pointee.header), to: UnsafePointer(channel), machine: machine), .bound)
        _ = channel.pointee.release()
      }
      let process = host.process(handles: 4, threads: 1)
      let thread = host.thread(in: process)
      var calls = DebugCalls(context: host.taskContext(process, thread: thread))
      XCTAssertEqual(calls.call(TarwinCall.debugIsAttached, []).first, 0)
      let rounds = 20_000
      costs.append(
        perOperation(rounds * 2) {
          for _ in 0..<rounds {
            _ = calls.call(TarwinCall.debugIsAttached, [])
            _ = calls.call(TarwinCall.debugBreak, [])
          }
        })
      print("DebugBreakBenchmarks beside \(live) lanes: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}

/// Exception-event wire encoding at scale: cost is linear in the words the
/// event carries and independent of unrelated exception state.
final class ExceptionWireBenchmarks: XCTestCase {
  func testLargeEventCostPerWordStaysLinearBenchmark() {
    func measure(registers: Int, backtrace: Int) -> Double {
      let registerWords = [UInt64](repeating: 0x11, count: registers)
      let frames = [UInt64](repeating: 0x22, count: backtrace)
      return registerWords.withUnsafeBufferPointer { registerSlice in
        frames.withUnsafeBufferPointer { frameSlice in
          let message = ExceptionMessage(
            cause: .pageNotMapped, threadKoid: 1, processKoid: 2, faultingAddress: 3,
            registers: registerSlice, backtrace: frameSlice)!
          let count = exceptionWireByteCount(registers: registers, backtrace: backtrace)!
          let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
          defer { storage.deallocate() }
          let rounds = 2_000
          var valid = 0
          let ns = perOperation(rounds) {
            for round in 0..<rounds {
              if encodeExceptionMessage(
                message, exchange: UInt64(round + 1), lane: .systemCrashHandler,
                into: storage) == count,
                decodeExceptionMessage(bytes: UnsafeRawBufferPointer(storage)) != nil
              { valid += 1 }
            }
          }
          XCTAssertEqual(valid, rounds * 5)
          return ns / Double(registers + backtrace)
        }
      }
    }
    let small = measure(registers: 4, backtrace: 1)
    let large = measure(registers: 512, backtrace: 1_024)
    print("ExceptionWireBenchmarks: small \(small) ns/word, large \(large) ns/word")
    XCTAssertLessThan(large, small * 4)
  }
}
