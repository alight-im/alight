import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

/// One thread's observer, timer, port and handle calls. Like a kernel on its
/// way out of a call, it settles every space after each of them.
struct NameKernel {
  let host: Host
  var observers: ObserverKernel
  var timers: TimerKernel

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    observers = ObserverKernel(host, process, thread: thread)
    timers = TimerKernel(host, process, thread: thread)
  }

  mutating func settle() {
    while observers.ports.ports.settle() + observers.async.context.settle()
      + timers.context.settle() != 0
    {}
  }

  mutating func port() -> UInt64 { observers.port() }
  mutating func event() -> UInt64 { observers.event() }

  mutating func duplicate(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line)
    -> UInt64
  {
    let copy = observers.call(TarwinCall.handleDuplicate, [name, .max])
    XCTAssertEqual(copy.status, 0, file: file, line: line)
    return copy.first
  }

  mutating func observe(_ source: UInt64, port: UInt64, key: UInt64) -> UInt64 {
    observers.observe(source, TarwinSignal.user0, .once, port: port, key: key)
  }

  mutating func signal(_ event: UInt64) {
    observers.signal(event, set: TarwinSignal.user0)
    settle()
  }

  mutating func close(_ name: UInt64) {
    observers.close(name)
    settle()
  }

  mutating func take(_ port: UInt64, max: Int = 4) -> [Taken] {
    settle()
    return observers.take(port, max: max)
  }
}

final class NameCloseTests: XCTestCase {
  /// Tarwin §9.1: closing the name an observer was armed through cancels
  /// it. Its completion carries an error, the object is no longer observed
  /// and a later signal change posts nothing.
  func testClosingTheNameCancelsTheObserverArmedThroughIt() {
    let host = Host(channels: 1)
    var kernel = NameKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    let copy = kernel.duplicate(event)
    XCTAssertEqual(kernel.observe(copy, port: port, key: 7), 0)
    XCTAssertEqual(kernel.take(port), [])
    kernel.close(copy)
    XCTAssertEqual(host.ports.pointee.pendingCount, 0)
    let taken = kernel.take(port)
    XCTAssertEqual(taken.map(\.key), [7])
    XCTAssertNotEqual(taken.first?.error, 0)
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
    kernel.signal(event)
    XCTAssertEqual(kernel.take(port), [])
  }

  /// An observer armed through one name of an object is untouched when
  /// another name of the same object is closed.
  func testClosingADuplicateLeavesTheOtherNamesObserver() {
    let host = Host(channels: 1)
    var kernel = NameKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    let copy = kernel.duplicate(event)
    XCTAssertEqual(kernel.observe(event, port: port, key: 3), 0)
    kernel.close(copy)
    XCTAssertEqual(kernel.take(port), [])
    kernel.signal(event)
    XCTAssertEqual(
      kernel.take(port), [Taken(key: 3, error: 0, signals: UInt64(TarwinSignal.user0))])
  }

  /// Every operation armed through the name is cancelled, on every port it
  /// completes on, and operations armed through other names on the same
  /// ports are not.
  func testEveryOperationOfTheNameIsCancelledOnEveryPort() {
    let host = Host(channels: 1, events: 8, observed: 8)
    var kernel = NameKernel(host, host.process(handles: 32))
    let first = kernel.port()
    let second = kernel.port()
    let event = kernel.event()
    let copy = kernel.duplicate(event)
    let other = kernel.event()
    XCTAssertEqual(kernel.observe(copy, port: first, key: 1), 0)
    XCTAssertEqual(kernel.observe(other, port: first, key: 2), 0)
    XCTAssertEqual(kernel.observe(copy, port: first, key: 3), 0)
    XCTAssertEqual(kernel.observe(copy, port: second, key: 4), 0)
    XCTAssertEqual(kernel.observe(event, port: second, key: 5), 0)
    kernel.close(copy)
    var taken = kernel.take(first)
    XCTAssertEqual(Set(taken.map(\.key)), [1, 3])
    XCTAssertTrue(taken.allSatisfy { $0.error != 0 })
    taken = kernel.take(second)
    XCTAssertEqual(taken.map(\.key), [4])
    XCTAssertNotEqual(taken.first?.error, 0)
    kernel.signal(other)
    kernel.signal(event)
    XCTAssertEqual(kernel.take(first).map(\.key), [2])
    XCTAssertEqual(
      kernel.take(second), [Taken(key: 5, error: 0, signals: UInt64(TarwinSignal.user0))])
  }

  /// A timer armed through a name that is then closed completes as
  /// Cancelled without waiting for its deadline, and the timer, still
  /// alive through its other name, arms again.
  func testClosingTheNameCancelsTheTimerArmedThroughIt() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = NameKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let timer = kernel.timers.timer()
    let copy = kernel.duplicate(timer)
    XCTAssertEqual(kernel.timers.set(copy, at: 1 << 40, port: port, key: 9), 0)
    kernel.close(copy)
    let taken = kernel.take(port)
    XCTAssertEqual(taken.map(\.key), [9])
    XCTAssertNotEqual(taken.first?.error, 0)
    XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
    XCTAssertEqual(kernel.timers.set(timer, at: 2000, port: port, key: 10), 0)
    host.manualClock.store(2000, ordering: .relaxed)
    kernel.timers.fire()
    XCTAssertEqual(kernel.take(port).map(\.key), [10])
  }

  /// Names are per process: closing a name in one process does not cancel
  /// what another process armed through its own name of the same number.
  func testANameOfAnotherProcessIsNotCancelled() {
    let host = Host(channels: 1, events: 8, observed: 8)
    var mine = NameKernel(host, host.process(handles: 16))
    var theirs = NameKernel(host, host.process(handles: 16), thread: 1)
    let myPort = mine.port()
    let theirPort = theirs.port()
    let myEvent = mine.event()
    let theirEvent = theirs.event()
    let myCopy = mine.duplicate(myEvent)
    let theirCopy = theirs.duplicate(theirEvent)
    XCTAssertEqual(myCopy, theirCopy, "the two tables were filled alike")
    XCTAssertEqual(mine.observe(myCopy, port: myPort, key: 1), 0)
    XCTAssertEqual(theirs.observe(theirCopy, port: theirPort, key: 2), 0)
    mine.close(myCopy)
    XCTAssertEqual(mine.take(myPort).map(\.key), [1])
    XCTAssertEqual(theirs.take(theirPort), [])
    theirs.signal(theirEvent)
    XCTAssertEqual(
      theirs.take(theirPort), [Taken(key: 2, error: 0, signals: UInt64(TarwinSignal.user0))])
  }

  /// An operation that ended leaves nothing a later close could cancel:
  /// when its completion slot holds another name's operation, closing the
  /// first name leaves that one armed, and closing its own name cancels it.
  func testACloseAfterTheOperationEndedCancelsNothing() {
    let host = Host(channels: 1, events: 8, portCapacity: 2, observed: 8)
    var kernel = NameKernel(host, host.process(handles: 32))
    let port = kernel.port()
    let event = kernel.event()
    let early = kernel.duplicate(event)
    let late = kernel.duplicate(event)
    // Each round ends an operation armed through `early`, so every slot of
    // the port has held one by the time `late` arms.
    for key in UInt64(1)...4 {
      XCTAssertEqual(kernel.observe(early, port: port, key: key), 0)
      kernel.signal(event)
      XCTAssertEqual(kernel.take(port).map(\.key), [key])
      kernel.observers.signal(event, clear: TarwinSignal.user0)
    }
    XCTAssertEqual(kernel.observe(late, port: port, key: 20), 0)
    kernel.close(early)
    XCTAssertEqual(host.ports.pointee.pendingCount, 0)
    XCTAssertEqual(kernel.take(port), [])
    kernel.close(late)
    let taken = kernel.take(port)
    XCTAssertEqual(taken.map(\.key), [20])
    XCTAssertNotEqual(taken.first?.error, 0)
  }

  /// A name closed after the port its operation completed on has gone owes
  /// nothing, and the port's slot serves the next port as if new.
  func testAClosedPortLeavesNothingForTheNameToCancel() {
    let host = Host(channels: 1, ports: 1)
    var kernel = NameKernel(host, host.process(handles: 16))
    let event = kernel.event()
    let copy = kernel.duplicate(event)
    let gone = kernel.port()
    XCTAssertEqual(kernel.observe(copy, port: gone, key: 1), 0)
    kernel.close(gone)
    XCTAssertEqual(host.ports.pointee.portCount, 0)
    while host.ports.pointee.retiredCount != 0 { host.ports.pointee.reclaim() }
    let port = kernel.port()
    let again = kernel.duplicate(event)
    XCTAssertEqual(kernel.observe(again, port: port, key: 2), 0)
    kernel.close(copy)
    XCTAssertEqual(host.ports.pointee.pendingCount, 0)
    XCTAssertEqual(kernel.take(port), [])
    kernel.close(again)
    XCTAssertEqual(kernel.take(port).map(\.key), [2])
  }

  /// A space made without the owner storage keeps no index: a close cancels
  /// nothing there and costs nothing.
  func testASpaceWithoutOwnerStorageCancelsNothing() {
    let host = Host(channels: 1, portOwners: false)
    var kernel = NameKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    let copy = kernel.duplicate(event)
    XCTAssertEqual(kernel.observe(copy, port: port, key: 7), 0)
    kernel.close(copy)
    XCTAssertEqual(host.ports.pointee.pendingCount, 0)
    XCTAssertEqual(kernel.take(port), [])
  }
}
