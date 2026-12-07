import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

extension Host {
  /// An object a handler would receive exception messages through. The
  /// caller owns one reference to it.
  func handlerObject() -> UnsafeMutablePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.defaultCreated)!)
    return header
  }

  /// Thread `thread` of `process`, running in wait slot `slot`, faults at
  /// `address`; returns how delivery ended.
  func fault(
    _ process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64, slot: Int,
    cause: ExceptionCause = .pageNotMapped, address: UInt64 = 0xdead_0000
  ) -> ExceptionDeliveryOutcome {
    run(thread, on: slot)
    var context = taskContext(process, thread: thread, slot: slot)
    let registers: [UInt64] = [1, 2, 3]
    let frames: [UInt64] = [0x40_0010]
    return registers.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { frames in
        context.raise(
          ExceptionMessage(
            cause: cause, threadKoid: thread, processKoid: process.pointee.koid,
            faultingAddress: address, registers: registers, backtrace: frames)!)
      }
    }
  }

  func offered() -> [(lane: ExceptionDestination, exchange: UInt64, handler: UInt64, address: UInt64)] {
    exceptionEvents().offers
  }

  func recordedCrashes() -> [(thread: UInt64, address: UInt64, code: UInt16?, process: UInt64)] {
    exceptionEvents().crashes
  }
}

/// Tarwin §11.4: exception delivery over the kernel's task space.
final class ExceptionTests: XCTestCase {
  private struct World {
    let host: Host
    let launcher: UnsafeMutablePointer<ProcessCallState>
    let outer: UnsafePointer<ObjectHeader>
    let inner: UnsafePointer<ObjectHeader>
    let process: UnsafeMutablePointer<ProcessCallState>
    let thread: UInt64
    var exceptions: UnsafeMutablePointer<KernelExceptionSpace> { host.exceptions! }
    var machine: Host.Machine { host.machine(0) }
  }

  /// A process with one thread in a job inside a job under the root.
  private func world(lanes: Int = 16) -> World {
    let host = Host(events: 4, lanes: lanes)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    let outer = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(outer.status, 0)
    let inner = kernel.call(TarwinCall.jobCreate, [outer.first, host.policy()])
    XCTAssertEqual(inner.status, 0)
    let innerObject = host.object(inner.first, of: launcher)
    let process = host.process(handles: 4, in: innerObject)
    return World(
      host: host, launcher: launcher, outer: host.object(outer.first, of: launcher),
      inner: innerObject, process: process, thread: host.thread(in: process))
  }

  /// Bind a fresh handler to `lane`; the lane then holds its only reference.
  @discardableResult
  private func bind(_ world: World, _ lane: ExceptionLane) -> UInt64 {
    let handler = world.host.handlerObject()
    XCTAssertEqual(
      world.exceptions.pointee.bind(lane, to: UnsafePointer(handler), machine: world.machine),
      .bound)
    _ = handler.pointee.release()
    return handler.pointee.koid
  }

  private func exiting(_ world: World) -> Bool {
    world.host.tasks.pointee.gate(thread: world.thread, of: world.process) == .stop
  }

  /// Rule 1: the message goes to the thread's handler, the process's, each
  /// ancestor job's from the nearest, then the system crash handler's.
  /// Rule 3: when none handles it, the crash is recorded and the process
  /// terminates.
  func testAnUnhandledExceptionWalksEveryLaneThenEndsTheProcess() {
    let world = world()
    let host = world.host
    let processObject = world.process.pointee.header
    let threadObject = host.threadObject(world.thread)
    let onSystem = bind(world, .system)
    let onOuter = bind(world, .job(world.outer))
    let onProcess = bind(world, .process(processObject))
    let onInner = bind(world, .job(world.inner))
    let onThread = bind(world, .thread(threadObject))
    host.onOffer = { _, exchange, handler in
      world.exceptions.pointee.answer(
        thread: world.thread, exchange: exchange, handler: handler, response: .unhandled,
        machine: world.machine)
      return true
    }

    let outcome = host.fault(
      world.process, thread: world.thread, slot: 1, cause: .stackProtector, address: 0x1234)

    XCTAssertEqual(outcome, .processTerminatedUnhandled)
    XCTAssertEqual(host.offered().map(\.handler), [onThread, onProcess, onInner, onOuter, onSystem])
    XCTAssertEqual(
      host.offered().map(\.lane),
      [
        .thread(threadKoid: world.thread), .process(processKoid: world.process.pointee.koid),
        .job(jobKoid: world.inner.pointee.koid), .job(jobKoid: world.outer.pointee.koid),
        .systemCrashHandler,
      ])
    XCTAssertTrue(host.offered().allSatisfy { $0.address == 0x1234 })
    XCTAssertEqual(host.recordedCrashes().count, 1)
    XCTAssertEqual(host.recordedCrashes().first?.thread, world.thread)
    XCTAssertEqual(host.recordedCrashes().first?.process, world.process.pointee.koid)
    XCTAssertEqual(host.recordedCrashes().first?.code, ExceptionCause.stackProtector.tirRuntimeCode)
    XCTAssertTrue(exiting(world))
    // The process is already ending: a later kill changes nothing.
    XCTAssertFalse(
      host.tasks.pointee.terminate(
        world.process, cause: TaskExit(.killed, code: 0), machine: world.machine))
  }

  /// Rule 1: a handler that resumes the thread ends the route there.
  func testAResumeStopsTheRouteAtThatLane() {
    let world = world()
    let host = world.host
    let onProcess = bind(world, .process(world.process.pointee.header))
    bind(world, .job(world.inner))
    bind(world, .system)
    host.onOffer = { _, exchange, handler in
      world.exceptions.pointee.answer(
        thread: world.thread, exchange: exchange, handler: handler, response: .resumeThread,
        machine: world.machine)
      return true
    }

    let outcome = host.fault(world.process, thread: world.thread, slot: 1)

    XCTAssertEqual(outcome, .resumed(.process(processKoid: world.process.pointee.koid)))
    XCTAssertEqual(host.offered().map(\.handler), [onProcess])
    XCTAssertTrue(host.recordedCrashes().isEmpty)
    XCTAssertFalse(exiting(world))
    XCTAssertEqual(host.tasks.pointee.gate(thread: world.thread, of: world.process), .dispatch)
  }

  /// Rule 1: a handler that terminates the thread stops that thread, not
  /// its process, and no crash is recorded.
  func testATerminateStopsOnlyTheThread() {
    let world = world()
    let host = world.host
    let other = host.thread(in: world.process)
    bind(world, .job(world.outer))
    host.onOffer = { _, exchange, handler in
      world.exceptions.pointee.answer(
        thread: world.thread, exchange: exchange, handler: handler, response: .terminateThread,
        machine: world.machine)
      return true
    }

    let outcome = host.fault(world.process, thread: world.thread, slot: 1)

    XCTAssertEqual(outcome, .threadTerminated(.job(jobKoid: world.outer.pointee.koid)))
    XCTAssertEqual(host.tasks.pointee.gate(thread: world.thread, of: world.process), .stop)
    XCTAssertEqual(host.tasks.pointee.gate(thread: other, of: world.process), .dispatch)
    XCTAssertTrue(host.recordedCrashes().isEmpty)
  }

  /// Rule 3 with nothing bound, and with no lanes in the kernel at all.
  func testAnExceptionWithNoHandlerAnywhereEndsTheProcess() {
    for lanes in [16, 0] {
      let world = world(lanes: lanes)
      let outcome = world.host.fault(world.process, thread: world.thread, slot: 1)
      XCTAssertEqual(outcome, .processTerminatedUnhandled)
      XCTAssertTrue(world.host.offered().isEmpty)
      XCTAssertEqual(world.host.recordedCrashes().count, 1)
      XCTAssertEqual(world.host.recordedCrashes().first?.process, world.process.pointee.koid)
      XCTAssertTrue(exiting(world))
    }
  }

  /// The faulting thread sleeps until its handler answers; only the answer
  /// that names the open exchange and comes from that handler counts, once.
  func testTheThreadSleepsUntilItsHandlerAnswersTheOpenExchange() {
    let world = world()
    let host = world.host
    let onThread = bind(
      world, .thread(host.threadObject(world.thread)))
    let onProcess = bind(world, .process(world.process.pointee.header))
    let faulting = Running { host.fault(world.process, thread: world.thread, slot: 1) }
    waitUntil { host.isBlocked(1) && host.offered().count == 1 }
    let first = host.offered()[0]
    let exceptions = world.exceptions
    func answer(_ exchange: UInt64, _ handler: UInt64, _ response: ExceptionResponse) -> Bool {
      exceptions.pointee.answer(
        thread: world.thread, exchange: exchange, handler: handler, response: response,
        machine: world.machine)
    }

    XCTAssertFalse(answer(first.exchange &+ 1, onThread, .resumeThread))
    XCTAssertFalse(answer(first.exchange, onProcess, .resumeThread))
    XCTAssertFalse(answer(first.exchange, onThread &+ 1000, .resumeThread))
    XCTAssertTrue(host.isBlocked(1))
    XCTAssertTrue(answer(first.exchange, onThread, .unhandled))
    XCTAssertFalse(answer(first.exchange, onThread, .resumeThread))

    waitUntil { host.offered().count == 2 && host.isBlocked(1) }
    let second = host.offered()[1]
    XCTAssertEqual(second.handler, onProcess)
    XCTAssertNotEqual(second.exchange, first.exchange)
    // The first lane's exchange is over: its handler can no longer decide.
    XCTAssertFalse(answer(first.exchange, onThread, .resumeThread))
    XCTAssertFalse(answer(second.exchange, onThread, .resumeThread))
    XCTAssertTrue(answer(second.exchange, onProcess, .resumeThread))
    XCTAssertEqual(
      faulting.result(), .resumed(.process(processKoid: world.process.pointee.koid)))
    XCTAssertFalse(answer(second.exchange, onProcess, .terminateThread))
    XCTAssertEqual(host.tasks.pointee.gate(thread: world.thread, of: world.process), .dispatch)
  }

  /// A handler that goes away while a thread waits on it passes the
  /// exception on; so does one that cannot take the message.
  func testAHandlerThatGoesAwayOrRefusesPassesTheExceptionOn() {
    let world = world()
    let host = world.host
    let onProcess = bind(world, .process(world.process.pointee.header))
    let onInner = bind(world, .job(world.inner))
    let onOuter = bind(world, .job(world.outer))
    host.onOffer = { _, _, handler in handler != onInner }
    let faulting = Running { host.fault(world.process, thread: world.thread, slot: 1) }
    waitUntil { host.isBlocked(1) && host.offered().count == 1 }

    XCTAssertEqual(world.exceptions.pointee.handlerClosed(koid: onOuter, machine: world.machine), 0)
    XCTAssertTrue(host.isBlocked(1))
    XCTAssertEqual(world.exceptions.pointee.handlerClosed(koid: onProcess, machine: world.machine), 1)

    waitUntil { host.offered().count == 3 && host.isBlocked(1) }
    XCTAssertEqual(host.offered().map(\.handler), [onProcess, onInner, onOuter])
    XCTAssertTrue(
      world.exceptions.pointee.answer(
        thread: world.thread, exchange: host.offered()[2].exchange, handler: onOuter,
        response: .resumeThread, machine: world.machine))
    XCTAssertEqual(faulting.result(), .resumed(.job(jobKoid: world.outer.pointee.koid)))
  }

  /// A thread never waits on a handler object that no longer exists: when
  /// the lane is rebound and the old handler is destroyed, the exception
  /// the old handler was offered goes on to the next lane.
  func testADestroyedHandlerPassesTheExceptionOn() {
    let world = world()
    let host = world.host
    bind(world, .process(world.process.pointee.header))
    let onSystem = bind(world, .system)
    let faulting = Running { host.fault(world.process, thread: world.thread, slot: 1) }
    waitUntil { host.isBlocked(1) && host.offered().count == 1 }

    // Rebinding drops the lane's reference, the last one to the old handler.
    bind(world, .process(world.process.pointee.header))

    waitUntil { host.offered().count == 2 && host.isBlocked(1) }
    XCTAssertEqual(host.offered()[1].handler, onSystem)
    XCTAssertTrue(
      world.exceptions.pointee.answer(
        thread: world.thread, exchange: host.offered()[1].exchange, handler: onSystem,
        response: .resumeThread, machine: world.machine))
    XCTAssertEqual(faulting.result(), .resumed(.systemCrashHandler))
  }

  /// §11.5: a thread killed while it waits on a handler leaves the wait and
  /// stops; that is not a crash, and a late answer finds nothing.
  func testAKillEndsTheWaitWithoutACrash() {
    let world = world()
    let host = world.host
    let onProcess = bind(world, .process(world.process.pointee.header))
    bind(world, .system)
    let faulting = Running { host.fault(world.process, thread: world.thread, slot: 1) }
    waitUntil { host.isBlocked(1) && host.offered().count == 1 }

    XCTAssertTrue(host.tasks.pointee.terminate(
      world.process, cause: TaskExit(.killed, code: 9), machine: world.machine))

    XCTAssertEqual(
      faulting.result(), .threadTerminated(.process(processKoid: world.process.pointee.koid)))
    XCTAssertEqual(host.offered().count, 1)
    XCTAssertTrue(host.recordedCrashes().isEmpty)
    XCTAssertFalse(
      world.exceptions.pointee.answer(
        thread: world.thread, exchange: host.offered()[0].exchange, handler: onProcess,
        response: .resumeThread, machine: world.machine))
  }

  /// A lane keeps its handler until it is rebound, unbound, or its subject
  /// is gone; then the handler's reference is released.
  func testALaneReleasesItsHandlerWhenItEnds() {
    let world = world()
    let host = world.host
    let exceptions = world.exceptions
    let threadObject = host.threadObject(world.thread)
    let first = bind(world, .system)
    XCTAssertFalse(host.counts().destroyed.contains(first))
    let second = bind(world, .system)
    XCTAssertTrue(host.counts().destroyed.contains(first))
    XCTAssertEqual(exceptions.pointee.laneCount, 1)
    XCTAssertTrue(exceptions.pointee.unbind(.system, machine: world.machine))
    XCTAssertTrue(host.counts().destroyed.contains(second))
    XCTAssertFalse(exceptions.pointee.unbind(.system, machine: world.machine))

    let onThread = bind(world, .thread(threadObject))
    let onProcess = bind(world, .process(world.process.pointee.header))
    XCTAssertEqual(exceptions.pointee.laneCount, 2)
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(world.thread, of: world.process, code: 0, machine: world.machine))
    XCTAssertTrue(host.counts().destroyed.contains(onThread))
    XCTAssertTrue(host.counts().destroyed.contains(onProcess))
    XCTAssertEqual(exceptions.pointee.laneCount, 0)

    // A terminated subject takes no handler, and the offer is not kept.
    let late = host.handlerObject()
    XCTAssertEqual(
      exceptions.pointee.bind(
        .process(world.process.pointee.header), to: UnsafePointer(late), machine: world.machine),
      .badState)
    XCTAssertEqual(
      exceptions.pointee.bind(.job(world.process.pointee.header), to: UnsafePointer(late), machine: world.machine),
      .badState)
    XCTAssertEqual(exceptions.pointee.laneCount, 0)
    XCTAssertFalse(host.counts().destroyed.contains(late.pointee.koid))
  }

  /// A job's lane ends when the job's object is destroyed.
  func testAJobLaneEndsWithItsJob() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    var objects = calls(host, launcher)
    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    let handler = host.handlerObject()
    XCTAssertEqual(
      host.exceptions!.pointee.bind(
        .job(host.object(job.first, of: launcher)), to: UnsafePointer(handler),
        machine: host.machine(0)),
      .bound)
    _ = handler.pointee.release()
    XCTAssertEqual(code(objects.call(TarwinCall.handleClose, [job.first])), 0)
    XCTAssertTrue(host.counts().destroyed.contains(handler.pointee.koid))
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 0)
  }

  /// An exception channel is a channel: no other object can be a lane's
  /// handler, and a refused handler leaves the lane as it was.
  func testOnlyAChannelCanHandleALane() {
    let world = world()
    let host = world.host
    let onProcess = bind(world, .process(world.process.pointee.header))
    XCTAssertNotEqual(
      world.exceptions.pointee.bind(
        .process(world.process.pointee.header), to: world.inner, machine: world.machine),
      .bound)

    host.onOffer = { _, _, _ in false }
    XCTAssertEqual(
      host.fault(world.process, thread: world.thread, slot: 1), .processTerminatedUnhandled)
    XCTAssertEqual(host.offered().map(\.handler), [onProcess])
  }

  /// When every lane record is in use a new lane is refused and nothing
  /// already bound is disturbed; a freed record is used again.
  func testLaneRecordsAreBoundedAndReused() {
    let world = world(lanes: 2)
    let exceptions = world.exceptions
    bind(world, .system)
    let onInner = bind(world, .job(world.inner))
    let extra = world.host.handlerObject()
    XCTAssertEqual(
      exceptions.pointee.bind(.job(world.outer), to: UnsafePointer(extra), machine: world.machine),
      .exhausted)
    XCTAssertTrue(exceptions.pointee.unbind(.system, machine: world.machine))
    XCTAssertEqual(
      exceptions.pointee.bind(.job(world.outer), to: UnsafePointer(extra), machine: world.machine),
      .bound)
    world.host.onOffer = { _, exchange, handler in
      exceptions.pointee.answer(
        thread: world.thread, exchange: exchange, handler: handler, response: .unhandled,
        machine: world.machine)
      return true
    }
    XCTAssertEqual(
      world.host.fault(world.process, thread: world.thread, slot: 1), .processTerminatedUnhandled)
    XCTAssertEqual(world.host.offered().map(\.handler), [onInner, extra.pointee.koid])
  }
}
