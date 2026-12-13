import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
@testable import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

/// `Port.enter` as a thread runs it up to the point where it lets go of the
/// handle table's lock and the port's: the turn is taken and its channel
/// operations are parked, and the thread is stopped there, before it carries
/// anything out. This is the state another thread of the process finds when
/// it calls `Port.cancel` or closes a handle while the first is between its
/// turn and its drain.
private struct StoppedAfterTheTurn: PortEnterCaller {
  typealias Work = RingPorts.Work
  typealias Scheduler = RingPorts.Scheduler
  var inner: RingPorts

  mutating func withPort(
    named name: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Work, inout Scheduler, UInt64
    ) -> PortEnterOutcome<KernelPortWaitTicket>
  ) -> PortEnterOutcome<KernelPortWaitTicket> {
    let space = inner.ports.ports
    let objects = inner.ports.calls.space
    let machine = inner.ports.calls.machine
    let process = inner.ports.calls.process.pointee.koid
    var scheduler = inner.ports.waiter()
    let joinsCalls = inner.routing != nil
    return inner.ports.calls.withWriter { table, lifecycle in
      let header: UnsafePointer<ObjectHeader>
      switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
      case .found(let grant):
        header = grant.header
        grant.drop { lifecycle.retire($0) }
      default: return .completed(CallResult(status: syscallStatus(2, 1)))
      }
      var work = KernelRingChannelWork(
        core: CorePortRingWork(
          backend: machine.ringBackend(
            KernelPortNotifications(objects: objects, machine: machine, header: header))),
        joinsCalls: joinsCalls)
      return space.pointee.withPort(header) { port in
        body(&port, &table, process, &work, &scheduler, machine.monotonic())
      } ?? .completed(CallResult(status: syscallStatus(3, 1)))
    }
  }

  mutating func park(_ ticket: KernelPortWaitTicket) -> PortWaitEnd { inner.park(ticket) }
}

extension ChannelRingUser {
  /// Take the port's turn and stop before the parked operations are
  /// carried out.
  fileprivate func turnOnly(_ process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    var calls = PortEnterCalls(
      context: StoppedAfterTheTurn(inner: Self.ringPorts(host, process, thread: 0)))
    return calls.call(TarwinCall.portEnter, [port, 0]).status
  }
}

private let cancelledError: UInt32 = 26

/// Tarwin §16.3 ("`Port.cancel`"), §10.5 rule 2 and §9.4: a channel
/// operation that was consumed from the ring and has not been carried out
/// yet is an operation of its port like any other. Cancelling it, or closing
/// the name it was submitted on, ends it with one Cancelled completion and
/// nothing of it happens.
final class RingChannelCancelTests: XCTestCase {
  func testACancelledWriteIsNotWritten() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    user.store([7, 8, 9])
    user.write(key: 1, a, count: 3)
    user.write(key: 2, a, count: 2)
    XCTAssertEqual(user.turnOnly(process), timedOut)
    XCTAssertEqual(user.completions(), [])
    XCTAssertEqual(user.ports.call(TarwinCall.portCancel, [user.port, 1]).status, 0)
    XCTAssertEqual(user.enter(), 0)
    // The order of the two completions is the order they were submitted in.
    XCTAssertEqual(
      user.completions(),
      [
        RingCompletion(
          key: 1, error: cancelledError, result0: 0, result1: 0, detail: 0, subsystem: 1),
        RingCompletion(key: 2, error: 0, result0: 2, result1: 0, detail: 0),
      ])
    // Only the second message reached the channel.
    XCTAssertEqual(user.kernel.take(b).bytes, [7, 8])
    XCTAssertNotEqual(user.kernel.take(b).status, 0)
    XCTAssertEqual(user.enter(), timedOut)
    XCTAssertEqual(user.completions(), [])
  }

  func testACancelledReadLeavesTheMessageInTheChannel() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    user.store([4, 5])
    user.write(key: 1, a, count: 2)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.error), [0])
    user.store([0, 0, 0, 0], at: 1536)
    user.read(key: 2, b, offset: 1536, capacity: 4)
    XCTAssertEqual(user.turnOnly(process), timedOut)
    XCTAssertEqual(user.ports.call(TarwinCall.portCancel, [user.port, 2]).status, 0)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.error), [cancelledError])
    XCTAssertEqual(user.load(4, at: 1536), [0, 0, 0, 0])
    XCTAssertEqual(user.kernel.take(b).bytes, [4, 5])
  }

  /// §9.4: closing a name cancels the operations submitted through it; the
  /// handles a cancelled write named stay the caller's.
  func testClosingTheNameCancelsWhatWasSubmittedOnIt() {
    let host = Host(channels: 4)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let (c, d) = user.kernel.createPair()
    user.store([1])
    user.write(key: 1, a, count: 1, names: [c])
    XCTAssertEqual(user.turnOnly(process), timedOut)
    user.kernel.close(a)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.error), [cancelledError])
    // The peer sees the close and no message, and the handle did not move.
    XCTAssertNotEqual(user.kernel.take(b).status, 0)
    user.store([3])
    user.write(key: 2, c, count: 1)
    user.read(key: 3, d, offset: 1536, capacity: 4)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.error), [0, 0])
    XCTAssertEqual(user.load(1, at: 1536), [3])
    XCTAssertEqual(user.enter(), timedOut)
  }

  /// A port closed with operations parked on it carries none of them out
  /// and leaves nothing behind.
  func testClosingThePortDropsWhatIsParked() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    user.store([1, 2])
    user.write(key: 1, a, count: 2)
    XCTAssertEqual(user.turnOnly(process), timedOut)
    user.kernel.close(user.port)
    user.ports.ports.settle()
    XCTAssertNotEqual(user.kernel.take(b).status, 0)
    user.kernel.close(a)
    user.kernel.close(b)
    user.ports.ports.settle()
    user.kernel.reclaimAll()
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
    XCTAssertEqual(host.ringPinCount, 0)
  }
}
