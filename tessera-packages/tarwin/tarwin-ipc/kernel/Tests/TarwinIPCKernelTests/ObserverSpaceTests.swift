import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

typealias Observers = KernelObserverContext<Host.Machine>

/// One completion as a test reads it.
struct Taken: Equatable {
  var key: UInt64
  var error: UInt32
  var signals: UInt64
}

/// The port, event and `Object.waitAsync` providers composed over the
/// kernel's contexts for one thread. Like a kernel on its way out of a call,
/// it settles the observer space after every call.
struct ObserverKernel {
  let host: Host
  let thread: Int
  var ports: PortKernel
  var events: EventCalls<Context>
  var async: WaitAsyncCalls<Observers>

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    self.thread = thread
    ports = PortKernel(host, process, thread: thread)
    let context = host.context(process, thread: thread, objectWait: true)
    events = EventCalls(context: context)
    async = WaitAsyncCalls(
      context: Observers(
        calls: context, observers: UnsafePointer(host.observers), ports: UnsafePointer(host.ports)))
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    let result: CallResult
    switch number {
    case TarwinCall.objectWaitAsync: result = async.call(number, arguments)
    case TarwinCall.eventCreate, TarwinCall.eventPairCreate, TarwinCall.objectSignal:
      result = events.call(number, arguments)
    default: result = ports.call(number, arguments)
    }
    while async.context.settle() != 0 {}
    return result
  }

  mutating func event(file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let made = call(TarwinCall.eventCreate, [0])
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }

  mutating func port() -> UInt64 { ports.create() }

  mutating func observe(
    _ source: UInt64, _ mask: UInt32, _ mode: SignalWaitMode, port: UInt64, key: UInt64
  ) -> UInt64 {
    call(TarwinCall.objectWaitAsync, [source, UInt64(mask), UInt64(mode.rawValue), port, key])
      .status
  }

  mutating func signal(_ event: UInt64, set: UInt32 = 0, clear: UInt32 = 0) {
    XCTAssertEqual(call(TarwinCall.objectSignal, [event, UInt64(set), UInt64(clear)]).status, 0)
  }

  /// Every completion waiting on the port, up to `max`.
  mutating func take(_ port: UInt64, max: Int = 4) -> [Taken] {
    let at = thread * 64 + 8
    let address = Host.userBase + UInt64(at * 8)
    let result = call(TarwinCall.portWait, [port, address, UInt64(max), 0])
    guard result.status == 0 else { return [] }
    return (0..<Int(result.first)).map {
      Taken(
        key: host.words[at + $0 * 8],
        error: UInt32(truncatingIfNeeded: host.words[at + $0 * 8 + 1]),
        signals: host.words[at + $0 * 8 + 4])
    }
  }

  mutating func close(_ name: UInt64) {
    XCTAssertEqual(call(TarwinCall.handleClose, [name]).status, 0)
  }
}

private let a = TarwinSignal.user0
private let b = TarwinSignal.user0 << 1
private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

final class ObserverSpaceTests: XCTestCase {
  /// Tarwin §9.6: a one-shot observer posts one `Signal` completion to its
  /// port when a signal it watches is asserted, and none after that.
  func testAOneShotObserverCompletesOnce() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, a, .once, port: port, key: 7), 0)
    XCTAssertEqual(host.observers.pointee.observedCount, 1)
    XCTAssertEqual(kernel.take(port), [])
    kernel.signal(event, set: b)
    XCTAssertEqual(kernel.take(port), [])
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port), [Taken(key: 7, error: 0, signals: UInt64(a))])
    kernel.signal(event, clear: a)
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port), [])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// An observer armed while its signal is already asserted completes at
  /// once, and leaves nothing armed behind.
  func testAnObserverOfAnAssertedSignalCompletesWhenArmed() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    kernel.signal(event, set: a | b)
    XCTAssertEqual(kernel.observe(event, a, .once, port: port, key: 3), 0)
    XCTAssertEqual(kernel.take(port), [Taken(key: 3, error: 0, signals: UInt64(a))])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// A completion wakes a thread sleeping in `Port.wait` on the port.
  func testACompletionWakesASleepingWait() {
    let host = Host(channels: 1)
    let process = host.process(handles: 16)
    var kernel = ObserverKernel(host, process)
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, a, .once, port: port, key: 11), 0)
    let sleeper = Running { () -> [UInt64] in
      var other = PortKernel(host, process, thread: 1)
      return other.take(port, deadline: .max).packets.map(\.key)
    }
    waitUntil { host.isBlocked(1) }
    kernel.signal(event, set: a)
    XCTAssertEqual(sleeper.result(), [11])
  }

  /// Observers of one object are delivered in the order they were armed,
  /// whichever ports they deliver to.
  func testObserversAreDeliveredInArmingOrder() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let other = kernel.port()
    let event = kernel.event()
    for key in 1...6 {
      XCTAssertEqual(
        kernel.observe(event, a, .once, port: key == 4 ? other : port, key: UInt64(key)), 0)
    }
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port, max: 8).map(\.key), [1, 2, 3, 5, 6])
    XCTAssertEqual(kernel.take(other).map(\.key), [4])
  }

  /// Tarwin §16.2 with §16.3: signals written on one end of an event pair
  /// are observed on the other, and the last close of an end posts
  /// PEER_CLOSED through the surviving end's observers.
  func testAnEventPairSignalsAndClosesThroughPortObservers() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let made = kernel.call(TarwinCall.eventPairCreate, [])
    XCTAssertEqual(made.status, 0)
    let first = made.first
    let second = made.second
    XCTAssertNotEqual(first, second)

    XCTAssertEqual(kernel.observe(second, a, .once, port: port, key: 19), 0)
    XCTAssertEqual(
      kernel.observe(second, TarwinSignal.peerClosed, .once, port: port, key: 20), 0)
    kernel.signal(first, set: a)
    XCTAssertEqual(kernel.take(port), [Taken(key: 19, error: 0, signals: UInt64(a))])

    kernel.close(first)
    XCTAssertEqual(
      kernel.take(port), [Taken(key: 20, error: 0, signals: UInt64(TarwinSignal.peerClosed))])
    kernel.close(second)
  }

  /// A repeating observer reports again each time its completion has been
  /// taken while the signal stays asserted, and falls silent when the
  /// signal is cleared.
  func testARepeatingObserverReportsWhileTheSignalStays() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, a, .repeating, port: port, key: 5), 0)
    kernel.signal(event, set: a)
    for _ in 0..<3 {
      let got = kernel.take(port)
      XCTAssertEqual(got.map(\.key), [5])
      XCTAssertEqual(got.first?.signals, UInt64(a))
    }
    kernel.signal(event, clear: a)
    _ = kernel.take(port)
    XCTAssertEqual(kernel.take(port), [])
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port).map(\.key), [5])
    XCTAssertEqual(host.observers.pointee.observedCount, 1)
  }

  /// An edge observer reports a signal once for each time it rises.
  func testAnEdgeObserverReportsEachRise() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, a | b, .edge, port: port, key: 9), 0)
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port).map(\.signals), [UInt64(a)])
    XCTAssertEqual(kernel.take(port), [])
    kernel.signal(event, set: b)
    XCTAssertEqual(kernel.take(port).map(\.signals), [UInt64(b)])
    kernel.signal(event, clear: a)
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port).map(\.signals), [UInt64(a)])
    XCTAssertEqual(kernel.take(port), [])
  }

  /// `Port.cancel` ends an observer: its port receives one final completion
  /// carrying an error, and later signal changes post nothing.
  func testPortCancelEndsAnObserver() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, a, .repeating, port: port, key: 21), 0)
    XCTAssertEqual(kernel.observe(event, a, .once, port: port, key: 22), 0)
    let cancel = kernel.call(TarwinCall.portCancel, [port, 21])
    XCTAssertEqual(cancel.status, 0)
    let final = kernel.take(port)
    XCTAssertEqual(final.map(\.key), [21])
    XCTAssertNotEqual(final.first?.error, 0)
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port), [Taken(key: 22, error: 0, signals: UInt64(a))])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// Closing the port an observer delivers to removes the observer; the
  /// object's other observers are untouched.
  func testClosingAPortRemovesItsObservers() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let doomed = kernel.port()
    let port = kernel.port()
    let event = kernel.event()
    let other = kernel.event()
    XCTAssertEqual(kernel.observe(event, a, .repeating, port: doomed, key: 1), 0)
    XCTAssertEqual(kernel.observe(other, a, .once, port: doomed, key: 2), 0)
    XCTAssertEqual(kernel.observe(event, a, .once, port: port, key: 3), 0)
    XCTAssertEqual(host.observers.pointee.observedCount, 2)
    kernel.close(doomed)
    // The port space shuts the port on the next port call.
    XCTAssertEqual(kernel.take(port), [])
    XCTAssertEqual(host.observers.pointee.observedCount, 1)
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port).map(\.key), [3])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// An armed observer is an operation in flight on its object: the object
  /// outlives the handle it was armed through and is destroyed when its
  /// last observer goes.
  func testAnObservedObjectLivesUntilItsObserversGo() {
    let host = Host(channels: 1, events: 2)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, a, .repeating, port: port, key: 4), 0)
    kernel.close(event)
    for _ in 0..<8 { host.space.pointee.reclaim(limit: 8) }
    XCTAssertEqual(host.space.pointee.eventCount, 1)
    XCTAssertEqual(kernel.call(TarwinCall.portCancel, [port, 4]).status, 0)
    XCTAssertEqual(kernel.take(port).map(\.key), [4])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
    for _ in 0..<8 { host.space.pointee.reclaim(limit: 8) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// The call checks what it is given: the source needs Wait, the
  /// destination must be a port with Write, and the mask must name a signal.
  func testArmingChecksItsOperands() {
    let host = Host(channels: 1)
    var kernel = ObserverKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    XCTAssertEqual(kernel.observe(event, 0, .once, port: port, key: 1), status(1))
    XCTAssertEqual(kernel.observe(event ^ 1 << 40, a, .once, port: port, key: 1), status(2))
    XCTAssertEqual(kernel.observe(event, a, .once, port: event, key: 1), status(3))
    let blind = kernel.call(TarwinCall.handleDuplicate, [event, TarwinRights.signal])
    XCTAssertEqual(blind.status, 0)
    XCTAssertEqual(kernel.observe(blind.first, a, .once, port: port, key: 1), status(4))
    let reader = kernel.call(TarwinCall.handleDuplicate, [port, TarwinRights.wait])
    XCTAssertEqual(reader.status, 0)
    XCTAssertEqual(kernel.observe(event, a, .once, port: reader.first, key: 1), status(4))
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port), [])
  }

  /// The observers of one object and the observed objects are both bounded;
  /// past either bound the fixed kernel storage refusal is OutOfMemory and
  /// nothing is armed, and what a finished observer held serves the next.
  func testThePoolsAreBoundedAndReused() {
    let host = Host(channels: 1, events: 8, portCapacity: 64, observed: 2)
    var kernel = ObserverKernel(host, host.process(handles: 32))
    let port = kernel.port()
    let event = kernel.event()
    var armed = 0
    while kernel.observe(event, a, .once, port: port, key: UInt64(armed)) == 0 {
      armed += 1
      guard armed < 1000 else { return XCTFail("one object took unbounded observers") }
    }
    XCTAssertEqual(kernel.observe(event, a, .once, port: port, key: 99), status(30))
    let second = kernel.event()
    let third = kernel.event()
    XCTAssertEqual(kernel.observe(second, a, .once, port: port, key: 100), 0)
    XCTAssertEqual(kernel.observe(third, a, .once, port: port, key: 101), status(30))
    kernel.signal(event, set: a)
    XCTAssertEqual(kernel.take(port, max: 16).count, armed)
    for round in 0..<200 {
      XCTAssertEqual(kernel.observe(third, a, .once, port: port, key: UInt64(round)), 0)
      kernel.signal(third, set: a)
      XCTAssertEqual(kernel.take(port).map(\.key), [UInt64(round)])
      kernel.signal(third, clear: a)
    }
  }

  /// Threads arming, signalling, cancelling and draining at once lose no
  /// completion: every one-shot observer armed ends in exactly one
  /// completion on its port.
  func testConcurrentArmingAndSignallingLoseNothing() {
    let host = Host(channels: 1, events: 8, threads: 8, portCapacity: 64, observed: 8)
    let process = host.process(handles: 64)
    var kernel = ObserverKernel(host, process)
    let port = kernel.port()
    let events = (0..<3).map { _ in kernel.event() }
    let rounds = 400
    let signaller = Running { () -> Int in
      var mine = ObserverKernel(host, process, thread: 1)
      var flips = 0
      for round in 0..<rounds * 4 {
        let event = events[round % events.count]
        mine.signal(event, set: a)
        mine.signal(event, clear: a)
        flips += 1
      }
      return flips
    }
    let canceller = Running { () -> Int in
      var mine = ObserverKernel(host, process, thread: 2)
      for round in 0..<rounds {
        _ = mine.call(TarwinCall.portCancel, [port, UInt64(round)])
      }
      return 0
    }
    var seen: [UInt64: Int] = [:]
    var armed = 0
    for round in 0..<rounds {
      if kernel.observe(events[round % events.count], a, .once, port: port, key: UInt64(round)) == 0
      {
        armed += 1
      }
      for packet in kernel.take(port, max: 4) { seen[packet.key, default: 0] += 1 }
    }
    _ = signaller.result()
    _ = canceller.result()
    for event in events { kernel.signal(event, set: a) }
    while true {
      let got = kernel.take(port, max: 4)
      if got.isEmpty { break }
      for packet in got { seen[packet.key, default: 0] += 1 }
    }
    XCTAssertEqual(seen.count, armed)
    XCTAssertTrue(seen.values.allSatisfy { $0 == 1 })
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
    XCTAssertEqual(host.observers.pointee.pendingCount, 0)
  }
}
