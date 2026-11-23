import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSync
import TarwinSyscall
import XCTest

private let contextKey: pthread_key_t = {
  var key = pthread_key_t()
  pthread_key_create(&key, nil)
  return key
}()
private func hostContext() -> Int { Int(bitPattern: pthread_getspecific(contextKey)) - 1 }
private func becomeContext(_ index: Int?) {
  pthread_setspecific(contextKey, UnsafeRawPointer(bitPattern: (index ?? -1) + 1))
}

private final class Cycles: @unchecked Sendable {
  static let shared = Cycles()
  private let lock = NSLock()
  private var seen: [(Int, Int)] = []
  func add(_ held: Int, _ acquiring: Int) { lock.withLock { seen.append((held, acquiring)) } }
  var all: [(Int, Int)] { lock.withLock { seen } }
}

/// Tarwin §15.1: the call kernel's locks are classed, and a debug build
/// records the order the calls take them in. The calls of every provider,
/// from several threads, must leave an order with no cycle and nothing held;
/// an acquisition against the recorded order stops the test process.
final class CallKernelLockOrderTests: XCTestCase {
  func testTheCallsTakeTheirLocksInOneOrder() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let classes = 32, contexts = 8, depth = 8
    let edges = UnsafeMutableBufferPointer<LockOrderEdge>.allocate(capacity: classes * classes)
    for i in edges.indices { edges.initializeElement(at: i, to: LockOrderEdge()) }
    let search = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 2 * classes)
    search.initialize(repeating: 0)
    let depths = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: contexts)
    depths.initialize(repeating: 0)
    let stacks = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: contexts * depth)
    stacks.initialize(repeating: 0)
    let validator = UnsafeMutablePointer<LockOrderValidator>.allocate(capacity: 1)
    validator.initialize(
      to: LockOrderValidator(
        edges: edges, search: search, depths: depths, stacks: stacks, classCount: classes,
        contextCount: contexts, depthLimit: depth)!)
    LockOrderDebug.install(
      UnsafePointer(validator), context: { hostContext() }, report: { Cycles.shared.add($0, $1) })
    defer {
      LockOrderDebug.uninstall()
      becomeContext(nil)
    }
    becomeContext(0)

    let host = Host(events: 64, threadObjects: 16)
    let process = host.process(handles: 256, threads: 16)
    let other = host.process(handles: 64)
    var objects = calls(host, process)
    var tasks = taskCalls(host, process)
    var threads = threadCalls(host, process)
    let event = objects.call(TarwinCall.eventCreate, [0]).first
    let word = Host.userBase + 256

    // Sleepers in each kind of wait, ended by a signal, a wake, a close, a
    // kill and a deadline.
    let made = threads.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(threads.call(TarwinCall.threadStart, [made.first])), 0)
    let victim = host.object(made.first, of: process).pointee.koid
    host.run(victim, on: 4)
    let pair = objects.call(TarwinCall.eventPairCreate, [])
    let sleepers: [Running<UInt64>] = [
      Running {
        becomeContext(1)
        var kernel = calls(host, process, thread: 1)
        return kernel.call(TarwinCall.objectWait, [event, UInt64(TarwinSignal.user0), .max]).status
      },
      Running {
        becomeContext(2)
        var kernel = calls(host, process, thread: 2)
        return kernel.call(TarwinCall.syncWait32, [word, 0, .max]).status
      },
      Running {
        becomeContext(3)
        var kernel = calls(host, process, thread: 3)
        return kernel.call(
          TarwinCall.objectWait, [pair.second, UInt64(TarwinSignal.peerClosed), .max]
        ).status
      },
      Running {
        becomeContext(4)
        var kernel = controlCalls(host, process, thread: victim, slot: 4)
        return kernel.call(TarwinCall.threadSleep, [.max]).status
      },
      Running {
        becomeContext(5)
        var kernel = controlCalls(host, process, slot: 5)
        return kernel.call(
          TarwinCall.threadSleep, [DispatchTime.now().uptimeNanoseconds + 5_000_000]
        ).status
      },
    ]
    for slot in 1...4 { waitUntil { host.isBlocked(slot) } }
    XCTAssertEqual(objects.call(TarwinCall.objectSignal, [event, UInt64(TarwinSignal.user0), 0]).status, 0)
    XCTAssertEqual(objects.call(TarwinCall.syncWake, [word, 1]).status, 0)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [pair.first]).status, 0)
    XCTAssertEqual(code(threads.call(TarwinCall.threadKill, [made.first])), 0)
    for sleeper in sleepers { XCTAssertNotNil(sleeper.result()) }

    // Jobs and processes: create, limit, freeze, kill, exit.
    let job = host.install(host.tasks.pointee.rootJob, in: process)
    let child = tasks.call(TarwinCall.jobCreate, [job, host.policy()])
    XCTAssertEqual(child.status, 0)
    let name = host.install(other.pointee.header, in: process)
    XCTAssertEqual(code(tasks.call(TarwinCall.processSuspend, [name])), 0)
    XCTAssertEqual(code(tasks.call(TarwinCall.processResume, [name])), 0)
    XCTAssertEqual(code(tasks.call(TarwinCall.processKill, [name])), 0)
    XCTAssertEqual(code(tasks.call(TarwinCall.jobKill, [child.first])), 0)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [child.first]).status, 0)
    _ = objects.call(TarwinCall.handleDuplicate, [event, TarwinRights.wait])
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [event]).status, 0)
    _ = tasks.call(TarwinCall.processExit, [0])
    host.settleEpoch()

    XCTAssertTrue(Cycles.shared.all.isEmpty)
    for context in 0..<contexts { XCTAssertEqual(validator.pointee.heldDepth(context: context), 0) }
    // The documented order was seen, never its reverse.
    let bucket = Int(LockClass.waitBucket.raw)
    let recorded = (0..<classes).flatMap { outer in
      (0..<classes).filter { validator.pointee.hasEdge(outer: outer, nested: $0) }.map { (outer, $0) }
    }
    XCTAssertFalse(recorded.isEmpty)
    XCTAssertTrue(validator.pointee.hasEdge(outer: Int(LockClass.callEventSlot.raw), nested: bucket))
    for (outer, nested) in recorded {
      XCTAssertFalse(validator.pointee.hasEdge(outer: nested, nested: outer), "\(outer) <-> \(nested)")
    }
    print("CallKernelLockOrderTests recorded order:", recorded)
  }
}
