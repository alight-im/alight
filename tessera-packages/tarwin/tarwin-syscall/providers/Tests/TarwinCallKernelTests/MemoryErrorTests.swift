import Foundation

@testable import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// Tarwin §18.5 over the task and crash-report owners: an uncorrectable
/// memory error terminates each user process once, reports MemoryError before
/// settlement and never displaces a termination cause that was already owned.
final class MemoryErrorTests: XCTestCase {
  private struct World {
    let host: Host
    let process: UnsafeMutablePointer<ProcessCallState>
    let thread: UInt64
    var machine: Host.Machine { host.machine(0) }

    func namedChannel() -> (koid: UInt64, name: UInt64) {
      let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      object.initialize(
        to: ObjectHeader(
          source: host.koids.pointee, ownerJob: 1, kind: TarwinKind.channel,
          maximumRights: TarwinRights.defaultCreated)!)
      let name = host.install(UnsafePointer(object), rights: TarwinRights.defaultCreated, in: process)
      _ = object.pointee.release()
      return (object.pointee.koid, name)
    }

    func setReporter(_ name: UInt64) {
      var calls = CrashReporterCalls(context: host.taskContext(process, thread: thread))
      XCTAssertEqual(calls.call(TarwinCall.crashSetReporter, [name]).status, 0)
    }

    func terminateForMemoryError(page: UInt64 = 0x2000_0000) -> Bool {
      let registers: [UInt64] = [0x40_0000, 0x40_1000, 7]
      let backtrace: [UInt64] = [0x40_0000, 0x40_0800]
      return registers.withUnsafeBufferPointer { registerSlice in
        backtrace.withUnsafeBufferPointer { frameSlice in
          let evidence = MemoryErrorCrashEvidence(
            threadKoid: thread, processKoid: process.pointee.koid, retiredPage: page,
            registers: registerSlice, backtrace: frameSlice)!
          return host.tasks.pointee.terminateForMemoryError(
            process, evidence: evidence, machine: machine)
        }
      }
    }
  }

  private func world() -> World {
    let host = Host(events: 4, lanes: 16)
    let process = host.process(handles: 8)
    return World(host: host, process: process, thread: host.thread(in: process))
  }

  func testMemoryErrorTerminationReportsCauseAndRetiredPageBeforeCrashRecording() {
    let world = world()
    let reporter = world.namedChannel()
    world.setReporter(reporter.name)
    let lanesBefore = world.host.exceptions?.pointee.laneCount
    world.host.onMemoryErrorReport = { _, _ in
      // The write must be inside the victim's lifecycle serialization: if
      // the process lock were free here, a concurrently stopping last thread
      // could settle the process and remove the reporter before this write.
      let acquired = world.process.pointee.lock.tryLock()
      XCTAssertFalse(acquired)
      if acquired { world.process.pointee.lock.unlock() }
    }

    XCTAssertTrue(world.terminateForMemoryError())

    let events = world.host.memoryErrorEvents()
    XCTAssertEqual(events.reports.count, 1)
    XCTAssertEqual(events.reports.first?.reporter, reporter.koid)
    XCTAssertEqual(events.reports.first?.thread, world.thread)
    XCTAssertEqual(events.reports.first?.page, 0x2000_0000)
    // The reporter copy is written before the system crash record, matching
    // the unhandled-exception report order. Its lane is still bound when the
    // write happens: settlement cannot have removed it first.
    XCTAssertEqual(events.reports.first?.recorded, 0)
    XCTAssertEqual(events.reports.first?.lanes, lanesBefore)
    XCTAssertEqual(events.crashes.count, 1)
    XCTAssertEqual(events.crashes.first?.process, world.process.pointee.koid)
    XCTAssertEqual(world.host.tasks.pointee.gate(thread: world.thread, of: world.process), .stop)
  }

  func testAConcurrentLastThreadStopCannotSettleBeforeMemoryErrorEvidence() {
    let world = world()
    world.setReporter(world.namedChannel().name)
    let reportEntered = DispatchSemaphore(value: 0)
    let allowReport = DispatchSemaphore(value: 0)
    world.host.onMemoryErrorReport = { _, _ in
      reportEntered.signal()
      XCTAssertEqual(allowReport.wait(timeout: .now() + 5), .success)
    }

    let termination = Running { world.terminateForMemoryError() }
    XCTAssertEqual(reportEntered.wait(timeout: .now() + 5), .success)
    // The last thread finishes while the report write is still inside the
    // victim's lifecycle serialization. If that serialization were missing,
    // this stop would settle the process and remove the reporter before the
    // blocked write could exist.
    let stopped = Running {
      world.host.tasks.pointee.threadStopped(
        world.thread, of: world.process, code: 0, machine: world.host.machine(1))
    }
    usleep(1_000)
    allowReport.signal()

    XCTAssertEqual(termination.result(), true)
    XCTAssertEqual(stopped.result(), true)
    XCTAssertEqual(world.host.memoryErrorEvents().reports.count, 1)
    XCTAssertEqual(world.host.memoryErrorEvents().crashes.count, 1)
    XCTAssertEqual(world.host.memoryCrashesBeforeTermination, [1])
  }

  func testOnlyTheWinningTerminationCauseReportsMemoryError() {
    let world = world()
    let reporter = world.namedChannel()
    world.setReporter(reporter.name)
    XCTAssertTrue(
      world.host.tasks.pointee.terminate(
        world.process, cause: TaskExit(.killed, code: 3), machine: world.machine))

    XCTAssertFalse(world.terminateForMemoryError())
    XCTAssertTrue(world.host.memoryErrorEvents().reports.isEmpty)
    XCTAssertTrue(world.host.memoryErrorEvents().crashes.isEmpty)
  }

  func testAReporterFailureDoesNotStopRecordingOrTermination() {
    let world = world()
    world.setReporter(world.namedChannel().name)
    world.host.reporterAccepts = false

    XCTAssertTrue(world.terminateForMemoryError())
    XCTAssertEqual(world.host.memoryErrorEvents().reports.count, 1)
    XCTAssertEqual(world.host.memoryErrorEvents().crashes.count, 1)
    XCTAssertEqual(world.host.tasks.pointee.gate(thread: world.thread, of: world.process), .stop)
  }

  func testAProcessWithoutAReporterIsStillRecorded() {
    let world = world()

    XCTAssertTrue(world.terminateForMemoryError())
    XCTAssertTrue(world.host.memoryErrorEvents().reports.isEmpty)
    XCTAssertEqual(world.host.memoryErrorEvents().crashes.count, 1)
  }

  func testAnotherProcessReporterReceivesNothing() {
    let world = world()
    world.setReporter(world.namedChannel().name)
    let other = world.host.process(handles: 4)
    let otherThread = world.host.thread(in: other)
    let foreign = World(host: world.host, process: other, thread: otherThread)

    XCTAssertTrue(foreign.terminateForMemoryError())
    XCTAssertTrue(world.host.memoryErrorEvents().reports.isEmpty)
    XCTAssertEqual(world.host.memoryErrorEvents().crashes.count, 1)
    XCTAssertEqual(world.host.memoryErrorEvents().crashes.first?.process, other.pointee.koid)
  }

  func testEvidenceNamingAnotherProcessIsRefusedBeforeAnyReport() {
    let world = world()
    world.setReporter(world.namedChannel().name)
    let registers: [UInt64] = [1]
    registers.withUnsafeBufferPointer { registerSlice in
      let evidence = MemoryErrorCrashEvidence(
        threadKoid: world.thread, processKoid: world.process.pointee.koid + 1,
        retiredPage: 0x2000_0000, registers: registerSlice,
        backtrace: UnsafeBufferPointer(start: nil, count: 0))!
      XCTAssertFalse(
        world.host.tasks.pointee.terminateForMemoryError(
          world.process, evidence: evidence, machine: world.machine))
    }
    XCTAssertTrue(world.host.memoryErrorEvents().reports.isEmpty)
    XCTAssertTrue(world.host.memoryErrorEvents().crashes.isEmpty)
    XCTAssertNotEqual(
      world.host.tasks.pointee.gate(thread: world.thread, of: world.process), .stop)
  }

  func testMalformedEvidenceCannotBeConstructed() {
    let registers: [UInt64] = [1]
    registers.withUnsafeBufferPointer { registerSlice in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      XCTAssertNil(
        MemoryErrorCrashEvidence(
          threadKoid: 0, processKoid: 1, retiredPage: 1, registers: registerSlice,
          backtrace: empty))
      XCTAssertNil(
        MemoryErrorCrashEvidence(
          threadKoid: 1, processKoid: 0, retiredPage: 1, registers: registerSlice,
          backtrace: empty))
      XCTAssertNil(
        MemoryErrorCrashEvidence(
          threadKoid: 1, processKoid: 1, retiredPage: 0, registers: registerSlice,
          backtrace: empty))
      XCTAssertNil(
        MemoryErrorCrashEvidence(
          threadKoid: 1, processKoid: 1, retiredPage: 1, registers: empty,
          backtrace: empty))
    }
  }
}
