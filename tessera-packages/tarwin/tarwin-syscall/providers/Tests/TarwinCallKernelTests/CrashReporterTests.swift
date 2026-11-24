import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// LibTessera 20.2 over the kernel's task space: `Crash.setReporter` and the
/// report of a fatal fault (Tarwin §11.4 rule 3).
final class CrashReporterTests: XCTestCase {
  private struct World {
    let host: Host
    let process: UnsafeMutablePointer<ProcessCallState>
    let thread: UInt64
    var machine: Host.Machine { host.machine(0) }

    /// A fresh object of `kind` named in the process's table with `rights`.
    /// The table holds its only reference.
    func named(kind: UInt32 = TarwinKind.channel, rights: UInt64 = TarwinRights.defaultCreated)
      -> (koid: UInt64, name: UInt64)
    {
      let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      object.initialize(
        to: ObjectHeader(
          source: host.koids.pointee, ownerJob: 1, kind: kind,
          maximumRights: TarwinRights.genericMask)!)
      let name = host.install(UnsafePointer(object), rights: rights, in: process)
      XCTAssertNotEqual(name, 0)
      _ = object.pointee.release()
      return (object.pointee.koid, name)
    }

    func setReporter(_ name: UInt64) -> CallResult {
      var calls = CrashReporterCalls(context: host.taskContext(process, thread: thread))
      return calls.call(TarwinCall.crashSetReporter, [name])
    }

    func close(_ name: UInt64) {
      var calls = HandleCalls(context: host.context(process, thread: 0))
      XCTAssertEqual(calls.call(TarwinCall.handleClose, [name]).status, 0)
    }
  }

  private func world(lanes: Int = 16) -> World {
    let host = Host(events: 4, lanes: lanes)
    let process = host.process(handles: 8)
    return World(host: host, process: process, thread: host.thread(in: process))
  }

  /// The registered channel is written the report of an unhandled fault,
  /// before the crash handler records it and the process ends.
  func testAFatalFaultIsReportedToTheRegisteredChannel() {
    let world = world()
    let host = world.host
    let reporter = world.named()
    XCTAssertEqual(world.setReporter(reporter.name).status, 0)

    let outcome = host.fault(world.process, thread: world.thread, slot: 1, address: 0x7777)

    XCTAssertEqual(outcome, .processTerminatedUnhandled)
    let reports = host.crashReports()
    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.reporter, reporter.koid)
    XCTAssertEqual(reports.first?.thread, world.thread)
    XCTAssertEqual(reports.first?.address, 0x7777)
    XCTAssertEqual(reports.first?.recorded, 0)
    XCTAssertEqual(host.recordedCrashes().count, 1)
    XCTAssertEqual(host.tasks.pointee.gate(thread: world.thread, of: world.process), .stop)
  }

  /// A reporter decides nothing: a handler that resumes the thread leaves it
  /// without a report, and a channel that cannot take the report does not
  /// keep the crash from being recorded.
  func testOnlyAFatalFaultIsReported() {
    let world = world()
    let host = world.host
    XCTAssertEqual(world.setReporter(world.named().name).status, 0)
    let handler = host.handlerObject()
    XCTAssertEqual(
      host.exceptions!.pointee.bind(.system, to: UnsafePointer(handler), machine: world.machine),
      .bound)
    _ = handler.pointee.release()
    var response = ExceptionResponse.resumeThread
    host.onOffer = { _, exchange, koid in
      host.exceptions!.pointee.answer(
        thread: world.thread, exchange: exchange, handler: koid, response: response,
        machine: world.machine)
      return true
    }

    XCTAssertEqual(
      host.fault(world.process, thread: world.thread, slot: 1), .resumed(.systemCrashHandler))
    XCTAssertTrue(host.crashReports().isEmpty)
    XCTAssertTrue(host.recordedCrashes().isEmpty)

    response = .unhandled
    host.reporterAccepts = false
    XCTAssertEqual(
      host.fault(world.process, thread: world.thread, slot: 1), .processTerminatedUnhandled)
    XCTAssertEqual(host.crashReports().count, 1)
    XCTAssertEqual(host.recordedCrashes().count, 1)
  }

  /// A process with no reporter is reported to nobody, whatever other
  /// processes registered.
  func testAReporterServesItsOwnProcessOnly() {
    let world = world()
    let host = world.host
    XCTAssertEqual(world.setReporter(world.named().name).status, 0)
    let other = host.process(handles: 4)
    let thread = host.thread(in: other)

    XCTAssertEqual(host.fault(other, thread: thread, slot: 1), .processTerminatedUnhandled)

    XCTAssertTrue(host.crashReports().isEmpty)
    XCTAssertEqual(host.recordedCrashes().count, 1)
    XCTAssertNotEqual(host.tasks.pointee.gate(thread: world.thread, of: world.process), .stop)
  }

  /// A second registration replaces the first, whose channel is let go.
  func testANewRegistrationDropsThePreviousOne() {
    let world = world()
    let host = world.host
    let first = world.named()
    let second = world.named()
    XCTAssertEqual(world.setReporter(first.name).status, 0)
    world.close(first.name)
    XCTAssertFalse(host.counts().destroyed.contains(first.koid))
    XCTAssertEqual(world.setReporter(second.name).status, 0)
    XCTAssertTrue(host.counts().destroyed.contains(first.koid))

    _ = host.fault(world.process, thread: world.thread, slot: 1)

    XCTAssertEqual(host.crashReports().map(\.reporter), [second.koid])
  }

  /// The kernel keeps the channel for the process's life and no longer: the
  /// registration survives the handle and ends when the process has.
  func testTheRegistrationEndsWithTheProcess() {
    let world = world()
    let host = world.host
    let reporter = world.named()
    XCTAssertEqual(world.setReporter(reporter.name).status, 0)
    world.close(reporter.name)
    XCTAssertFalse(host.counts().destroyed.contains(reporter.koid))
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 1)

    XCTAssertTrue(
      host.tasks.pointee.threadStopped(
        world.thread, of: world.process, code: 0, machine: world.machine))

    XCTAssertTrue(host.counts().destroyed.contains(reporter.koid))
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 0)
    XCTAssertTrue(host.crashReports().isEmpty)
    // Nothing is left to report for a process that has ended.
    let late = world.named()
    XCTAssertNotEqual(world.setReporter(late.name).status, 0)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 0)
  }

  /// The name must be a channel the caller may write to, and the caller
  /// must hold the entitlement; a refused call registers nothing.
  func testRegistrationIsRefusedWithoutAuthority() {
    let world = world()
    let host = world.host
    let registered = world.setReporter(world.named().name)
    XCTAssertEqual(registered.status, 0)
    let channel = world.named()
    let unknown = world.setReporter(0x7fff_0000)
    let event = world.setReporter(world.named(kind: TarwinKind.event).name)
    let readOnly = world.setReporter(world.named(rights: TarwinRights.read).name)
    host.crashReportsEntitled = false
    let unentitled = world.setReporter(channel.name)

    for refused in [unknown, event, readOnly, unentitled] {
      XCTAssertNotEqual(refused.status, 0)
    }
    // Each refusal is told apart from the others.
    XCTAssertEqual(Set([unknown, event, readOnly, unentitled].map(\.code)).count, 4)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 1)

    _ = host.fault(world.process, thread: world.thread, slot: 1)
    XCTAssertEqual(host.crashReports().count, 1)
    XCTAssertNotEqual(host.crashReports().first?.reporter, channel.koid)
  }

  /// Registrations share the bounded record pool with the exception lanes;
  /// a full pool refuses, and a record returns when its process ends.
  func testRegistrationsAreBoundedAndReused() {
    let world = world(lanes: 2)
    let host = world.host
    let second = host.process(handles: 4)
    let secondThread = host.thread(in: second)
    let third = World(host: host, process: host.process(handles: 4), thread: 0)
    XCTAssertEqual(world.setReporter(world.named().name).status, 0)
    XCTAssertEqual(
      World(host: host, process: second, thread: secondThread).setReporter(
        World(host: host, process: second, thread: secondThread).named().name
      ).status, 0)
    let name = third.named().name
    XCTAssertNotEqual(third.setReporter(name).status, 0)

    XCTAssertTrue(
      host.tasks.pointee.threadStopped(secondThread, of: second, code: 0, machine: world.machine))

    XCTAssertEqual(third.setReporter(name).status, 0)
  }

  /// A kernel that delivers no exceptions has nothing to report through.
  func testAKernelWithoutExceptionDeliveryRefuses() {
    let world = world(lanes: 0)
    XCTAssertNil(world.host.exceptions)
    XCTAssertNotEqual(world.setReporter(world.named().name).status, 0)
  }
}
