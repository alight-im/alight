import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// Tarwin §11.4 exception control through the train-private Debug calls
/// (decision EX-223): a debugger with the registered Debug resource attaches
/// exception channels to thread, process and job lanes, detaches them, and
/// the holder of the selected channel answers an open exchange exactly once.
final class ExceptionControlTests: XCTestCase {
  private struct World {
    let host: Host
    let debugger: UnsafeMutablePointer<ProcessCallState>
    let process: UnsafeMutablePointer<ProcessCallState>
    let thread: UInt64
    let debug, subject, channel: UInt64
    var machine: Host.Machine { host.machine(0) }

    init(host: Host, threadSubject: Bool = true) {
      self.host = host
      debugger = host.process(handles: 8)
      process = host.process(handles: 4)
      thread = host.thread(in: process)
      let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
        capacity: TarwinResourceKind.kindCount)
      slots.initialize(repeating: ResourceSlot())
      let directory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
      directory.initialize(to: ResourceDirectory(slots: slots)!)
      let object = host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
      precondition(directory.pointee.register(object.pointee, kind: .debug) == .created)
      directory.pointee.seal()
      host.tasks.pointee.bind(resources: UnsafePointer(directory))
      debug = host.install(object, rights: ResourceDirectory.maximumRights, in: debugger)
      let selected = threadSubject ? host.threadObject(thread) : process.pointee.header
      subject = host.install(selected, rights: TarwinRights.inspect, in: debugger)
      let handler = host.make(TarwinKind.channel, rights: TarwinRights.genericMask)
      channel = host.install(
        handler, rights: TarwinRights.read | TarwinRights.write | TarwinRights.transfer,
        in: debugger)
    }

    func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
      var calls = ExceptionControlCalls(context: host.taskContext(debugger))
      return calls.call(number, arguments)
    }

    func bind(subject: UInt64? = nil, channel: UInt64? = nil, resource: UInt64? = nil)
      -> CallResult
    {
      call(TarwinCall.debugBindException, [resource ?? debug, subject ?? self.subject, channel ?? self.channel])
    }

    func unbind(subject: UInt64? = nil, resource: UInt64? = nil) -> CallResult {
      call(TarwinCall.debugUnbindException, [resource ?? debug, subject ?? self.subject])
    }

    func answer(_ exchange: UInt64, response: UInt64, channel: UInt64? = nil) -> CallResult {
      call(
        TarwinCall.debugAnswerException,
        [channel ?? self.channel, thread, exchange, response])
    }
  }

  private func code(_ result: CallResult) -> UInt32 { result.code }

  /// A thread lane accepts the attachment, replaces cleanly, detaches once,
  /// and reports a missing lane after that.
  func testTheDebugResourceBindsRebindsAndUnbindsAThreadLane() {
    let host = Host(events: 4, lanes: 8)
    let world = World(host: host)
    XCTAssertEqual(world.bind().status, 0)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 1)

    let secondHandler = host.make(TarwinKind.channel, rights: TarwinRights.genericMask)
    let second = host.install(
      secondHandler, rights: TarwinRights.read | TarwinRights.write, in: world.debugger)
    XCTAssertEqual(world.bind(channel: second).status, 0)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 1)

    XCTAssertEqual(world.unbind().status, 0)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 0)
    XCTAssertEqual(code(world.unbind()), 20)
  }

  /// The subject's object type, not an extra mode word, chooses process and
  /// thread lanes; a job handle chooses the job lane.
  func testTheSubjectTypeChoosesTheLane() {
    let host = Host(events: 4, lanes: 8)
    let world = World(host: host, threadSubject: false)
    XCTAssertEqual(world.bind().status, 0)
    XCTAssertEqual(world.unbind().status, 0)

    let root = host.install(host.tasks.pointee.rootJob, rights: TarwinRights.inspect, in: world.debugger)
    XCTAssertEqual(world.bind(subject: root).status, 0)
    XCTAssertEqual(world.unbind(subject: root).status, 0)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 0)
  }

  /// Attachment is authority-bearing: the resource must be the registered
  /// Debug resource, the subject must be a task object, and the channel must
  /// be writable. Every refusal changes no lane.
  func testAttachmentRequiresTheDebugResourceAndSuitableHandles() {
    let host = Host(events: 4, lanes: 8)
    let world = World(host: host)
    let event = host.make(TarwinKind.event, rights: TarwinRights.genericMask)
    let badSubject = host.install(event, rights: TarwinRights.inspect, in: world.debugger)
    let readOnly = host.make(TarwinKind.channel, rights: TarwinRights.genericMask)
    let readOnlyName = host.install(readOnly, rights: TarwinRights.read, in: world.debugger)
    let ordinary = host.process(handles: 4)
    let unregistered = host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    let unstamped = host.install(unregistered, rights: ResourceDirectory.maximumRights, in: ordinary)
    var ordinaryCalls = ExceptionControlCalls(context: host.taskContext(ordinary))

    XCTAssertEqual(code(world.bind(subject: badSubject)), 3)
    XCTAssertEqual(code(world.bind(channel: readOnlyName)), 4)
    XCTAssertEqual(
      code(ordinaryCalls.call(TarwinCall.debugBindException, [unstamped, world.subject, world.channel])),
      5)
    XCTAssertEqual(host.exceptions!.pointee.laneCount, 0)
  }

  /// The handler channel answers the exact exchange once. A resumed fault
  /// reaches no crash reporter and records no crash; a stale serial and a
  /// response outside the wire encoding are both refused.
  func testAHandlerAnswersAnOpenExceptionExchangeExactlyOnce() {
    let host = Host(events: 4, lanes: 8)
    let world = World(host: host)
    XCTAssertEqual(world.bind().status, 0)
    var answered = false
    host.onOffer = { lane, exchange, koid in
      XCTAssertEqual(lane, .thread(threadKoid: world.thread))
      XCTAssertEqual(koid, host.object(world.channel, of: world.debugger).pointee.koid)
      XCTAssertEqual(self.code(world.answer(exchange, response: 3)), 1)
      XCTAssertEqual(world.answer(exchange, response: 1).status, 0)
      XCTAssertEqual(self.code(world.answer(exchange, response: 1)), 20)
      answered = true
      return true
    }

    XCTAssertEqual(host.fault(world.process, thread: world.thread, slot: 1), .resumed(.thread(threadKoid: world.thread)))
    XCTAssertTrue(answered)
    XCTAssertTrue(host.recordedCrashes().isEmpty)
    XCTAssertTrue(host.crashReports().isEmpty)
  }

  /// An unhandled answer continues routing at the next lane, preserving the
  /// thread → process → job → system ordering rather than treating a Debug
  /// answer as delivery failure.
  func testAnUnhandledAnswerFallsThroughToTheProcessLane() {
    let host = Host(events: 4, lanes: 8)
    let world = World(host: host)
    XCTAssertEqual(world.bind().status, 0)
    let processSubject = host.install(
      world.process.pointee.header, rights: TarwinRights.inspect, in: world.debugger)
    let processHandler = host.make(TarwinKind.channel, rights: TarwinRights.genericMask)
    let processChannel = host.install(
      processHandler, rights: TarwinRights.read | TarwinRights.write, in: world.debugger)
    XCTAssertEqual(world.bind(subject: processSubject, channel: processChannel).status, 0)
    var lanes: [ExceptionDestination] = []
    host.onOffer = { lane, exchange, koid in
      lanes.append(lane)
      let response: UInt64 = lane == .thread(threadKoid: world.thread) ? 0 : 2
      let channel = lane == .thread(threadKoid: world.thread) ? world.channel : processChannel
      return world.answer(exchange, response: response, channel: channel).status == 0
    }

    XCTAssertEqual(host.fault(world.process, thread: world.thread, slot: 1), .threadTerminated(.process(processKoid: world.process.pointee.koid)))
    XCTAssertEqual(lanes, [.thread(threadKoid: world.thread), .process(processKoid: world.process.pointee.koid)])
  }
}
