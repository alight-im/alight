import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

typealias Ports = KernelPortContext<Host.Machine>

/// The completion array of a `Port.wait`: the host's word array stands for
/// the caller's pinned pages.
struct PortMemory: PortWaitUserOutput {
  let host: Host
  var userRange: Range<UInt64> { Host.userBase..<Host.userBase + UInt64(host.wordCount * 8) }
  mutating func withWritableCompletions(
    _ bytes: Range<UInt64>, _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult? {
    body(
      UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(host.words) + Int(bytes.lowerBound - Host.userBase),
        count: bytes.count))
  }
}

/// The port and handle providers composed over the kernel's port context the
/// way a kernel composes them, for one thread of one process. Each thread
/// has its own stretch of the shared user memory.
struct PortKernel {
  let host: Host
  let thread: Int
  var ports: Ports
  var calls: PortCalls<Ports>
  var wait: PortWaitCalls<Ports, PortMemory, KernelPortWaiter<Host.Machine>>
  var handles: HandleCalls<Context>
  var waits: ObjectWaitCalls<Context>

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    self.thread = thread
    let context = host.context(process, thread: thread, objectWait: true)
    ports = Ports(
      calls: context, ports: UnsafePointer(host.ports), polling: host.polling.map { UnsafePointer($0) })
    calls = PortCalls(context: ports)
    wait = PortWaitCalls(space: ports, memory: PortMemory(host: host), scheduler: ports.waiter())
    handles = HandleCalls(context: context)
    waits = ObjectWaitCalls(context: context)
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    switch number {
    case TarwinCall.portCreate, TarwinCall.portPost, TarwinCall.portCancel:
      return calls.call(number, arguments)
    case TarwinCall.portWait: return wait.call(number, arguments)
    case TarwinCall.objectWait: return waits.call(number, arguments)
    default: return handles.call(number, arguments)
    }
  }

  // Sixty-four words of user memory per thread: the packet to post in the
  // first eight, a wait's completion array in the rest.
  private var base: Int { thread * 64 }
  private var address: UInt64 { Host.userBase + UInt64(base * 8) }

  mutating func create(file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let made = call(TarwinCall.portCreate, [0])
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }

  mutating func post(_ port: UInt64, key: UInt64, result: UInt64 = 0) -> UInt64 {
    for word in 0..<8 { host.words[base + word] = 0 }
    host.words[base] = key
    host.words[base + 4] = result
    return call(TarwinCall.portPost, [port, address]).status
  }

  /// Up to `max` completions as (key, first result), or the call's failure.
  mutating func take(_ port: UInt64, max: Int = 1, deadline: UInt64 = 0)
    -> (status: UInt64, packets: [(key: UInt64, result: UInt64)])
  {
    let at = base + 8
    let result = call(TarwinCall.portWait, [port, address + 64, UInt64(max), deadline])
    guard result.status == 0 else { return (result.status, []) }
    return (
      0,
      (0..<Int(result.first)).map { (host.words[at + $0 * 8], host.words[at + $0 * 8 + 4]) }
    )
  }

  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }
}

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

final class PortSpaceTests: XCTestCase {
  /// Tarwin §16.3: what is posted to a port is what a wait returns, in the
  /// order it was posted, and a wait that finds nothing and may not sleep
  /// times out.
  func testPostedCompletionsAreReturnedInOrder() {
    let host = Host(channels: 1)
    var kernel = PortKernel(host, host.process(handles: 8))
    let port = kernel.create()
    XCTAssertEqual(kernel.take(port).status, timedOut)
    XCTAssertEqual(kernel.post(port, key: 7, result: 70), 0)
    XCTAssertEqual(kernel.post(port, key: 8, result: 80), 0)
    XCTAssertEqual(kernel.post(port, key: 9, result: 90), 0)
    let two = kernel.take(port, max: 2)
    XCTAssertEqual(two.packets.map(\.key), [7, 8])
    XCTAssertEqual(two.packets.map(\.result), [70, 80])
    XCTAssertEqual(kernel.take(port, max: 2).packets.map(\.key), [9])
    XCTAssertEqual(kernel.take(port).status, timedOut)
  }

  /// A full queue refuses a post until a wait has made room.
  func testAFullPortRefusesUntilAWait() {
    let host = Host(channels: 1, portCapacity: 4)
    var kernel = PortKernel(host, host.process(handles: 8))
    let port = kernel.create()
    var accepted: UInt64 = 0
    while kernel.post(port, key: accepted) == 0 {
      accepted += 1
      guard accepted < 1000 else { return XCTFail("the queue never filled") }
    }
    XCTAssertGreaterThan(accepted, 0)
    XCTAssertEqual(kernel.take(port).packets.map(\.key), [0])
    XCTAssertEqual(kernel.post(port, key: 100), 0)
  }

  /// Tarwin §9.6: a port is `READABLE` while it holds a completion, to
  /// `Object.wait` like any other object.
  func testAPortIsReadableWhileItHoldsACompletion() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    let readable = UInt64(TarwinSignal.readable)
    XCTAssertEqual(kernel.call(TarwinCall.objectWait, [port, readable, 0]).status, timedOut)
    let sleeper = Running { () -> CallResult in
      var other = PortKernel(host, process, thread: 1)
      return other.call(TarwinCall.objectWait, [port, readable, .max])
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(kernel.post(port, key: 1), 0)
    XCTAssertEqual(sleeper.result()?.status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectWait, [port, readable, 0]).status, 0)
    XCTAssertEqual(kernel.take(port).packets.count, 1)
    XCTAssertEqual(kernel.call(TarwinCall.objectWait, [port, readable, 0]).status, timedOut)
  }

  /// A thread sleeping in `Port.wait` is woken by a post and returns the
  /// completion; one whose deadline passes first times out.
  func testASleepingWaitReturnsThePostedCompletion() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    let sleeper = Running { () -> [UInt64] in
      var other = PortKernel(host, process, thread: 1)
      return other.take(port, deadline: .max).packets.map(\.key)
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(kernel.post(port, key: 42), 0)
    XCTAssertEqual(sleeper.result(), [42])
    let soon = host.context(process, thread: 0).machine.monotonic() + 20_000_000
    XCTAssertEqual(kernel.take(port, deadline: soon).status, timedOut)
  }

  /// One completion wakes one sleeper, the one that has waited longest; the
  /// others sleep on.
  func testEachCompletionWakesOneSleeper() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    var sleepers: [Running<[UInt64]>] = []
    for thread in 1...3 {
      sleepers.append(
        Running {
          var other = PortKernel(host, process, thread: thread)
          return other.take(port, deadline: .max).packets.map(\.key)
        })
      waitUntil { host.isBlocked(thread) }
    }
    XCTAssertEqual(kernel.post(port, key: 1), 0)
    XCTAssertEqual(sleepers[0].result(), [1])
    usleep(20_000)
    XCTAssertTrue(host.isBlocked(2))
    XCTAssertTrue(host.isBlocked(3))
    XCTAssertEqual(kernel.post(port, key: 2), 0)
    XCTAssertEqual(sleepers[1].result(), [2])
    XCTAssertEqual(kernel.post(port, key: 3), 0)
    XCTAssertEqual(sleepers[2].result(), [3])
  }

  /// Tarwin §9.1: closing the name a thread waits through completes its
  /// wait with `Cancelled`; a thread waiting through a duplicate sleeps on
  /// and still gets the next completion.
  func testClosingTheNameCancelsItsSleeper() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    let copy = kernel.call(TarwinCall.handleDuplicate, [port, .max])
    XCTAssertEqual(copy.status, 0)
    let first = Running { () -> UInt64 in
      var other = PortKernel(host, process, thread: 1)
      return other.take(port, deadline: .max).status
    }
    waitUntil { host.isBlocked(1) }
    let second = Running { () -> [UInt64] in
      var other = PortKernel(host, process, thread: 2)
      return other.take(copy.first, deadline: .max).packets.map(\.key)
    }
    waitUntil { host.isBlocked(2) }
    kernel.close(port)
    XCTAssertEqual(first.result(), cancelled)
    XCTAssertTrue(host.isBlocked(2))
    XCTAssertEqual(kernel.post(copy.first, key: 5), 0)
    XCTAssertEqual(second.result(), [5])
  }

  /// Withdrawing Wait in handle replacement revokes the operation that
  /// intersected it: the sleeper pinned to the old capability completes
  /// cancelled even though the port itself still has a writeable name.
  func testReplacementDroppingWaitCancelsItsSleeper() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    let sleeper = Running { () -> UInt64 in
      var other = PortKernel(host, process, thread: 1)
      return other.take(port, deadline: .max).status
    }
    waitUntil { host.isBlocked(1) }

    let replacement = kernel.call(TarwinCall.handleReplace, [port, TarwinRights.write])

    XCTAssertEqual(replacement.status, 0)
    XCTAssertEqual(sleeper.result(), cancelled)
  }

  /// Only a port name reaches a port, and only with the right the call
  /// needs.
  func testOnlyPortNamesWithTheRightReachAPort() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    XCTAssertEqual(kernel.post(port ^ 1 << 40, key: 1), status(2))
    var events = EventCalls(context: host.context(process, thread: 0))
    let event = events.call(TarwinCall.eventCreate, [0])
    XCTAssertEqual(event.status, 0)
    XCTAssertEqual(kernel.post(event.first, key: 1), status(3))
    XCTAssertEqual(kernel.take(event.first).status, status(3))
    // A duplicate without Write can be waited on but not posted to.
    let reader = kernel.call(TarwinCall.handleDuplicate, [port, TarwinRights.wait])
    XCTAssertEqual(reader.status, 0)
    XCTAssertEqual(kernel.post(reader.first, key: 1), status(4))
    XCTAssertEqual(kernel.post(port, key: 2), 0)
    XCTAssertEqual(kernel.take(reader.first).packets.map(\.key), [2])
  }

  /// A closed port's slot serves a later port: creating and closing far more
  /// ports than the pool holds never runs out, and an undelivered completion
  /// dies with its port.
  func testThePoolIsRecycledThroughTheReadEpoch() {
    let host = Host(channels: 1, ports: 3)
    var kernel = PortKernel(host, host.process(handles: 8))
    for round in 0..<200 {
      let port = kernel.create()
      XCTAssertEqual(kernel.post(port, key: UInt64(round)), 0)
      if round % 2 == 0 { XCTAssertEqual(kernel.take(port).packets.map(\.key), [UInt64(round)]) }
      kernel.close(port)
    }
    let last = kernel.create()
    XCTAssertEqual(kernel.take(last).status, timedOut)
    XCTAssertLessThanOrEqual(host.ports.pointee.portCount, 3)
    // With every slot in use the pool says so.
    var held = [last]
    while true {
      let made = kernel.call(TarwinCall.portCreate, [0])
      if made.status != 0 {
        XCTAssertEqual(made.status, status(30))
        break
      }
      held.append(made.first)
      guard held.count <= 3 else { return XCTFail("the pool gave more ports than it holds") }
    }
    XCTAssertEqual(held.count, 3)
  }

  /// Threads of several processes post to and wait on their own and a shared
  /// port at once; every completion posted is returned exactly once.
  func testThreadsShareAPortConcurrently() {
    let host = Host(channels: 1, ports: 8, portCapacity: 64)
    let process = host.process(handles: 32)
    var kernel = PortKernel(host, process)
    let port = kernel.create()
    let posters = 3
    let each = 400
    var running: [Running<UInt64>] = []
    for thread in 1...posters {
      running.append(
        Running {
          var other = PortKernel(host, process, thread: thread)
          var sum: UInt64 = 0
          for round in 0..<each {
            let key = UInt64(thread * 10_000 + round)
            while other.post(port, key: key) != 0 { usleep(50) }
            sum += key
            // A private port lives and dies beside the shared one. While
            // another thread is inside a lookup the closed ports cannot be
            // taken back yet, and the pool may say it is empty for a moment.
            var made = other.call(TarwinCall.portCreate, [0])
            while made.status == status(30) {
              usleep(50)
              made = other.call(TarwinCall.portCreate, [0])
            }
            guard made.status == 0 else { return 0 }
            _ = other.post(made.first, key: 1)
            other.close(made.first)
          }
          return sum
        })
    }
    var taken = 0
    var sum: UInt64 = 0
    let limit = Date(timeIntervalSinceNow: 60)
    while taken < posters * each, Date() < limit {
      let soon = host.context(process, thread: 0).machine.monotonic() + 50_000_000
      for packet in kernel.take(port, max: 4, deadline: soon).packets {
        taken += 1
        sum += packet.key
      }
    }
    XCTAssertEqual(taken, posters * each)
    XCTAssertEqual(sum, running.compactMap { $0.result() }.reduce(0, +))
    XCTAssertEqual(kernel.take(port).status, timedOut)
  }
}
