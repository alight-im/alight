import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

/// The process's side of a ring-backed port: the Memory object it shares
/// with the kernel and the calls it makes about the port.
struct RingUser {
  static let entries: UInt32 = 64
  static var length: UInt64 { PortRingCreate.requiredLength(count: entries, stride: 64)! }
  let host: Host
  let thread: Int
  var kernel: PortKernel
  var enterCalls: PortEnterCalls<Ports>

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    self.thread = thread
    kernel = PortKernel(host, process, thread: thread)
    enterCalls = PortEnterCalls(context: kernel.ports)
  }

  /// `Port.create` with the ring descriptor in this thread's user memory.
  mutating func create(
    memory: UInt64, offset: UInt64 = 0, length: UInt64 = RingUser.length,
    count: UInt64 = UInt64(RingUser.entries)
  ) -> CallResult {
    let base = thread * 64
    let descriptor: [UInt64] = [memory, offset, length, count, 64, 0]
    for (index, word) in descriptor.enumerated() { host.words[base + index] = word }
    return kernel.call(TarwinCall.portCreate, [Host.userBase + UInt64(base * 8)])
  }

  mutating func enter(_ port: UInt64, deadline: UInt64 = 0) -> UInt64 {
    enterCalls.call(TarwinCall.portEnter, [port, deadline]).status
  }
}

/// The shared words of a ring pair, as the process maps them.
private func words(_ bytes: UnsafeMutableRawBufferPointer, offset: Int = 0)
  -> UnsafeBufferPointer<Atomic<UInt32>>
{
  let ring = UnsafeMutableRawBufferPointer(rebasing: bytes[offset..<offset + Int(RingUser.length)])
  return UnsafeBufferPointer(ring.bindMemory(to: Atomic<UInt32>.self))
}

private func sum(key: UInt64, _ a: UInt64, _ b: UInt64, call: UInt64 = RingSumCalls.sumCall)
  -> RingRecord
{
  PortSubmissionFrame(
    key: key, opcode: PortCallSubmission.opcode(call: call)!, object: a, deadline: 0, argument0: b
  ).record()
}

private func pair(_ record: borrowing RingRecord, _ word: Int) -> UInt64 {
  UInt64(record.words[word]) | UInt64(record.words[word + 1]) << 32
}

final class PortRingTests: XCTestCase {
  /// Tarwin §10.5 rules 1 to 3: a port created over a Memory object has
  /// rings there; an operation written to the submission ring is carried out
  /// when a thread calls `Port.enter`, in the submitting process, and its
  /// completion is read from the completion ring without another call.
  func testAnOperationSubmittedThroughTheRingCompletesInTheRing() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let made = user.create(memory: memory.name)
    XCTAssertEqual(made.status, 0)
    let port = made.first
    XCTAssertEqual(host.ringPinCount, 1)

    let shared = words(memory.bytes)
    var submit = RingEndpoint(fresh: shared, completion: false, producer: true)!
    var complete = RingEndpoint(fresh: shared, completion: true, producer: false)!
    // Nothing submitted and nothing completed: a caller that may not sleep
    // is told so.
    XCTAssertEqual(user.enter(port), timedOut)

    guard case .transferred = submit.push(sum(key: 70, 30, 12)),
      case .transferred = submit.push(sum(key: 71, 1, 2, call: 0x52)),
      case .transferred = submit.push(sum(key: 72, 5, 6))
    else { return XCTFail("the submission ring refused a record") }
    XCTAssertEqual(user.enter(port), 0)

    var record = RingRecord()
    var seen: [(key: UInt64, error: UInt32, result: UInt64)] = []
    while case .transferred = complete.pop(into: &record) {
      seen.append((pair(record, 0), record.words[2], pair(record, 8)))
    }
    XCTAssertEqual(seen.map(\.key), [70, 71, 72])
    XCTAssertEqual(seen.map(\.result), [42, 0, 11])
    // The call no owner carries completes with an error of its own; the
    // others succeed.
    XCTAssertEqual(seen[0].error, 0)
    XCTAssertNotEqual(seen[1].error, 0)
    XCTAssertEqual(seen[2].error, 0)
    let calls = host.counts()
    XCTAssertEqual(calls.destroyed, [])
    XCTAssertEqual(host.ringCalls.map(\.process), Array(repeating: process.pointee.koid, count: 3))

    // A completion posted to the port reaches the ring too, and wakes
    // nothing it does not have to.
    XCTAssertEqual(user.kernel.post(port, key: 99, result: 9), 0)
    guard case .transferred = complete.pop(into: &record) else {
      return XCTFail("the posted completion never reached the ring")
    }
    XCTAssertEqual(pair(record, 0), 99)
    XCTAssertEqual(pair(record, 8), 9)
  }

  /// `Port.enter` sleeps until a completion is in the ring, and a port
  /// without rings has no `Port.enter`.
  func testEnterSleepsUntilACompletionArrives() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let plain = user.kernel.create()
    XCTAssertEqual(user.enter(plain), status(10))

    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let port = user.create(memory: memory.name).first
    let shared = words(memory.bytes)
    var complete = RingEndpoint(fresh: shared, completion: true, producer: false)!
    let sleeper = Running { () -> UInt64 in
      var other = RingUser(host, process, thread: 1)
      return other.enter(port, deadline: .max)
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(user.kernel.post(port, key: 5, result: 50), 0)
    XCTAssertEqual(sleeper.result(), 0)
    var record = RingRecord()
    guard case .transferred = complete.pop(into: &record) else {
      return XCTFail("the sleeper returned without a completion in the ring")
    }
    XCTAssertEqual(pair(record, 0), 5)
    let soon = host.context(process, thread: 0).machine.monotonic() + 20_000_000
    XCTAssertEqual(user.enter(port, deadline: soon), timedOut)
  }

  /// Tarwin §9.1: closing the exact name a ring consumer entered through
  /// cancels that sleep. A duplicate name is a different waiting capability
  /// and stays asleep for the completion that arrives later.
  func testClosingTheNameCancelsAnEnterSleeper() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let port = user.create(memory: memory.name).first
    let copy = user.kernel.call(TarwinCall.handleDuplicate, [port, .max])
    XCTAssertEqual(copy.status, 0)
    let first = Running { () -> UInt64 in
      var other = RingUser(host, process, thread: 1)
      return other.enter(port, deadline: .max)
    }
    waitUntil { host.isBlocked(1) }
    let second = Running { () -> UInt64 in
      var other = RingUser(host, process, thread: 2)
      return other.enter(copy.first, deadline: .max)
    }
    waitUntil { host.isBlocked(2) }

    user.kernel.close(port)

    XCTAssertEqual(first.result(), cancelled)
    XCTAssertTrue(host.isBlocked(2))
    XCTAssertEqual(user.kernel.post(copy.first, key: 6), 0)
    XCTAssertEqual(second.result(), 0)
  }

  /// §9.3.2 and §10.5 rule 1: the Memory handle is checked for existence,
  /// type and rights in that order, the range must lie in the object, and
  /// one range backs one port. A refused creation leaves no port, no handle
  /// and no pin behind.
  func testARefusedRingCreationLeavesNothingBehind() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let plain = user.kernel.create()
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let readOnly = host.memory(
      bytes: Int(RingUser.length), in: process, rights: TarwinRights.read | TarwinRights.map)
    let before = host.ports.pointee.portCount

    XCTAssertEqual(user.create(memory: 0xdead_0000).status, status(2))
    XCTAssertEqual(user.create(memory: plain).status, status(3))
    XCTAssertEqual(user.create(memory: readOnly.name).status, status(4))
    // One page further than the object reaches.
    XCTAssertNotEqual(user.create(memory: memory.name, offset: 4096).status, 0)
    // A length that is not the ring's, and a count that is not a power of two.
    XCTAssertEqual(user.create(memory: memory.name, length: RingUser.length - 64).status, status(1))
    XCTAssertEqual(user.create(memory: memory.name, count: 100).status, status(1))
    XCTAssertEqual(host.ringPinCount, 0)
    XCTAssertEqual(host.ports.pointee.portCount, before)

    let first = user.create(memory: memory.name)
    XCTAssertEqual(first.status, 0)
    XCTAssertNotEqual(user.create(memory: memory.name).status, 0)
    XCTAssertEqual(host.ringPinCount, 1)
    XCTAssertEqual(host.ports.pointee.portCount, before + 1)
  }

  /// The rings stay pinned for as long as the port exists, whatever happens
  /// to the handle the Memory object was named through, and the pin is
  /// returned exactly once when the port is gone: the same range then backs
  /// a new port.
  func testTheRingPinLastsExactlyAsLongAsThePort() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let second = host.memory(bytes: Int(RingUser.length), in: process)
    let port = user.create(memory: memory.name).first
    let shared = words(memory.bytes)
    var submit = RingEndpoint(fresh: shared, completion: false, producer: true)!
    var complete = RingEndpoint(fresh: shared, completion: true, producer: false)!

    user.kernel.close(memory.name)
    XCTAssertEqual(host.ringPinCount, 1)
    guard case .transferred = submit.push(sum(key: 1, 2, 3)) else {
      return XCTFail("the submission ring refused a record")
    }
    XCTAssertEqual(user.enter(port), 0)
    var record = RingRecord()
    guard case .transferred = complete.pop(into: &record) else {
      return XCTFail("no completion after the Memory handle was closed")
    }
    XCTAssertEqual(pair(record, 8), 5)

    user.kernel.close(port)
    XCTAssertEqual(user.enter(port), status(2))
    user.kernel.ports.settle()
    XCTAssertEqual(host.ringPinCount, 0)
    XCTAssertEqual(host.ringUnpins, 1)

    // Other ports come and go without touching a pin.
    let plain = user.kernel.create()
    user.kernel.close(plain)
    user.kernel.ports.settle()
    XCTAssertEqual(host.ringUnpins, 1)
    XCTAssertEqual(user.create(memory: second.name).status, 0)
    XCTAssertEqual(host.ringPinCount, 1)
  }

  /// A creation that fails after the range was pinned (here the handle
  /// table is full) returns the pin and the port.
  func testACreationThatCannotInstallItsHandleReturnsThePin() {
    let host = Host(channels: 1, ports: 16)
    let process = host.process(handles: 4)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    var filled = 0
    while user.kernel.call(TarwinCall.portCreate, [0]).status == 0 {
      filled += 1
      guard filled < 16 else { return XCTFail("the handle table never filled") }
    }
    let before = host.ports.pointee.portCount
    XCTAssertNotEqual(user.create(memory: memory.name).status, 0)
    user.kernel.ports.settle()
    XCTAssertEqual(host.ringPinCount, 0)
    XCTAssertEqual(host.ports.pointee.portCount, before)
  }
}
