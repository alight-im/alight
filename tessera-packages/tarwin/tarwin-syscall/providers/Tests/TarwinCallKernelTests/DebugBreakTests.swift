import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// LibTessera 20.2 over the kernel's task space: `Debug.isAttached` and
/// `Debug.break` (Tarwin §11.4 rule 1).
final class DebugBreakTests: XCTestCase {
  private struct World {
    let host: Host
    let job: UnsafePointer<ObjectHeader>
    let process: UnsafeMutablePointer<ProcessCallState>
    let thread: UInt64
    var exceptions: UnsafeMutablePointer<KernelExceptionSpace> { host.exceptions! }
    var machine: Host.Machine { host.machine(0) }

    /// Bind a fresh handler to `lane`; the lane then holds its only reference.
    @discardableResult
    func bind(_ lane: ExceptionLane) -> UInt64 {
      let handler = host.handlerObject()
      XCTAssertEqual(
        exceptions.pointee.bind(lane, to: UnsafePointer(handler), machine: machine), .bound)
      _ = handler.pointee.release()
      return handler.pointee.koid
    }

    /// Every handler answers `response` as soon as it is offered a message.
    func answerAll(_ response: ExceptionResponse) {
      let world = self
      host.onOffer = { _, exchange, handler in
        world.exceptions.pointee.answer(
          thread: world.thread, exchange: exchange, handler: handler, response: response,
          machine: world.machine)
        return true
      }
    }

    func call(_ number: UInt64) -> CallResult {
      host.run(thread, on: 1)
      var calls = DebugCalls(context: host.taskContext(process, thread: thread, slot: 1))
      return calls.call(number, [])
    }

    var stopping: Bool { host.tasks.pointee.gate(thread: thread, of: process) == .stop }
  }

  /// A process with one thread in a job under the root.
  private func world() -> World {
    let host = Host(events: 4, lanes: 16)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(job.status, 0)
    let jobObject = host.object(job.first, of: launcher)
    let process = host.process(handles: 4, in: jobObject)
    return World(host: host, job: jobObject, process: process, thread: host.thread(in: process))
  }

  /// With no handler on the thread or its process nothing is attached, and
  /// a break does nothing: no message, no crash, the thread goes on.
  func testWithoutADebuggerABreakDoesNothing() {
    let world = world()
    XCTAssertEqual(world.call(TarwinCall.debugIsAttached).first, 0)
    let result = world.call(TarwinCall.debugBreak)
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(world.host.offered().isEmpty)
    XCTAssertTrue(world.host.recordedCrashes().isEmpty)
    XCTAssertFalse(world.stopping)
  }

  /// A handler on the process's lane is a debugger: the break reaches it as
  /// a breakpoint at the caller's place, and the call returns when it
  /// resumes the thread.
  func testABreakIsOfferedToTheProcessHandlerAsABreakpoint() {
    let world = world()
    let host = world.host
    let debugger = world.bind(.process(world.process.pointee.header))
    world.answerAll(.resumeThread)
    host.callerAddress = 0x40_5678
    XCTAssertEqual(world.call(TarwinCall.debugIsAttached).first, 1)

    XCTAssertEqual(world.call(TarwinCall.debugBreak).status, 0)

    XCTAssertEqual(host.offered().map(\.handler), [debugger])
    XCTAssertEqual(host.offered().map(\.address), [0x40_5678])
    XCTAssertEqual(host.offeredCauses, [.breakpoint])
    XCTAssertTrue(host.recordedCrashes().isEmpty)
    XCTAssertFalse(world.stopping)
  }

  /// A handler on the thread's own lane counts as well and is asked first.
  func testTheThreadHandlerIsAskedBeforeTheProcessHandler() {
    let world = world()
    let host = world.host
    let onProcess = world.bind(.process(world.process.pointee.header))
    let onThread = world.bind(.thread(host.threadObject(world.thread)))
    world.answerAll(.unhandled)
    XCTAssertEqual(world.call(TarwinCall.debugIsAttached).first, 1)

    XCTAssertEqual(world.call(TarwinCall.debugBreak).status, 0)

    XCTAssertEqual(host.offered().map(\.handler), [onThread, onProcess])
  }

  /// A break that the debugger leaves unhandled goes no further than the
  /// process: the job's handler and the system crash handler are not asked,
  /// no crash is recorded and the process goes on.
  func testAnUnhandledBreakNeverLeavesTheProcess() {
    let world = world()
    let host = world.host
    let debugger = world.bind(.process(world.process.pointee.header))
    world.bind(.job(world.job))
    world.bind(.system)
    world.answerAll(.unhandled)

    XCTAssertEqual(world.call(TarwinCall.debugBreak).status, 0)

    XCTAssertEqual(host.offered().map(\.handler), [debugger])
    XCTAssertTrue(host.recordedCrashes().isEmpty)
    XCTAssertFalse(world.stopping)
    XCTAssertEqual(world.process.pointee.header.pointee.signals & TarwinSignal.terminated, 0)
  }

  /// Handlers outside the process are not its debuggers: with only a job
  /// handler and the system crash handler, nothing is attached and a break
  /// offers nothing.
  func testAJobHandlerAndTheCrashHandlerAreNotDebuggers() {
    let world = world()
    world.bind(.job(world.job))
    world.bind(.system)
    world.answerAll(.resumeThread)

    XCTAssertEqual(world.call(TarwinCall.debugIsAttached).first, 0)
    XCTAssertEqual(world.call(TarwinCall.debugBreak).status, 0)
    XCTAssertTrue(world.host.offered().isEmpty)
  }

  /// A debugger that answers "terminate" stops the thread, as it would for
  /// a breakpoint instruction.
  func testTheDebuggerMayTerminateTheThreadAtABreak() {
    let world = world()
    world.bind(.process(world.process.pointee.header))
    world.answerAll(.terminateThread)

    XCTAssertEqual(world.call(TarwinCall.debugBreak).status, 0)

    XCTAssertTrue(world.stopping)
    XCTAssertEqual(world.host.taskEvents().stops.map(\.thread), [world.thread])
    XCTAssertTrue(world.host.recordedCrashes().isEmpty)
  }

  /// A debugger whose channel cannot take the message does not hold the
  /// thread: the call returns.
  func testADebuggerThatCannotTakeTheMessageDoesNotHoldTheThread() {
    let world = world()
    world.bind(.process(world.process.pointee.header))
    world.host.onOffer = { _, _, _ in false }

    XCTAssertEqual(world.call(TarwinCall.debugBreak).status, 0)

    XCTAssertEqual(world.host.offered().count, 1)
    XCTAssertFalse(world.stopping)
  }

  /// Once the debugger detaches, nothing is attached again.
  func testDetachingEndsTheAttachment() {
    let world = world()
    let lane = ExceptionLane.process(world.process.pointee.header)
    world.bind(lane)
    XCTAssertEqual(world.call(TarwinCall.debugIsAttached).first, 1)
    XCTAssertTrue(world.exceptions.pointee.unbind(lane, machine: world.machine))
    XCTAssertEqual(world.call(TarwinCall.debugIsAttached).first, 0)
  }
}
