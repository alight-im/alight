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

/// One completion as the process reads it from its completion ring.
struct Done: Equatable {
  var key: UInt64
  var error: UInt32
  var result: UInt64
}

/// A process with a ring-backed port, events and timers: what it writes to
/// the submission ring and reads from the completion ring.
struct RingProcess: ~Copyable {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var user: RingUser
  var observers: ObserverKernel
  var timers: TimerKernel
  let port: UInt64
  var submit: RingEndpoint
  var complete: RingEndpoint

  init(_ host: Host, handles: Int = 16) {
    self.host = host
    process = host.process(handles: handles)
    user = RingUser(host, process)
    observers = ObserverKernel(host, process)
    timers = TimerKernel(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    port = user.create(memory: memory.name).first
    let ring = UnsafeMutableRawBufferPointer(rebasing: memory.bytes[0..<Int(RingUser.length)])
    let shared = UnsafeBufferPointer(ring.bindMemory(to: Atomic<UInt32>.self))
    submit = RingEndpoint(fresh: shared, completion: false, producer: true)!
    complete = RingEndpoint(fresh: shared, completion: true, producer: false)!
  }

  mutating func push(_ frame: PortSubmissionFrame, file: StaticString = #filePath, line: UInt = #line)
  {
    guard case .transferred = submit.push(frame.record()) else {
      return XCTFail("the submission ring refused a record", file: file, line: line)
    }
  }

  mutating func wait(_ object: UInt64, mask: UInt32, _ options: WaitOptions, key: UInt64) {
    push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.signalWait.rawValue, object: object, deadline: 0,
        argument0: UInt64(mask), argument1: options.rawValue))
  }

  mutating func set(_ timer: UInt64, at first: UInt64, every period: UInt64 = 0, key: UInt64) {
    let opcode: PortSubmissionOpcode = period == 0 ? .timerSet : .timerSetPeriodic
    push(
      PortSubmissionFrame(
        key: key, opcode: opcode.rawValue, object: timer, deadline: 0, argument0: first,
        argument2: period))
  }

  /// One turn of the rings, then what a kernel does on its way out of a
  /// call: the observer and timer spaces settle.
  @discardableResult
  mutating func enter() -> UInt64 {
    let status = user.enter(port)
    settle()
    return status
  }

  mutating func settle() {
    while observers.async.context.settle() != 0 {}
    while timers.context.settle() != 0 {}
  }

  /// Everything in the completion ring, after a turn that publishes what
  /// has completed since the last one.
  mutating func completions() -> [Done] {
    enter()
    var record = RingRecord()
    var seen: [Done] = []
    while case .transferred = complete.pop(into: &record) {
      seen.append(
        Done(
          key: UInt64(record.words[0]) | UInt64(record.words[1]) << 32, error: record.words[2],
          result: UInt64(record.words[8]) | UInt64(record.words[9]) << 32))
    }
    return seen
  }

  var turnsOwed: Int {
    host.portEvents.filter { if case .scheduleTurn = $0 { true } else { false } }.count
  }
}

private struct SendableProcess: @unchecked Sendable {
  let state: UnsafeMutablePointer<ProcessCallState>
  init(_ state: UnsafeMutablePointer<ProcessCallState>) { self.state = state }
}

final class RingObjectTests: XCTestCase {
  /// Tarwin §10.5 rule 2 and §9.6: a signal wait written to the submission
  /// ring is an observer of its object. Nothing completes while the signal
  /// is clear; when it is raised the completion carries the submission's
  /// key and the asserted signals, once.
  func testASignalWaitSubmittedThroughTheRingCompletesWhenTheSignalRises() {
    let host = Host(channels: 1)
    var ring = RingProcess(host)
    let event = ring.observers.event()
    ring.wait(event, mask: TarwinSignal.user0, .once, key: 41)
    XCTAssertEqual(ring.completions(), [])
    XCTAssertEqual(host.observers.pointee.observedCount, 1)

    ring.observers.signal(event, set: TarwinSignal.user0)
    XCTAssertEqual(
      ring.completions(), [Done(key: 41, error: 0, result: UInt64(TarwinSignal.user0))])
    ring.observers.signal(event, clear: TarwinSignal.user0)
    ring.observers.signal(event, set: TarwinSignal.user0)
    XCTAssertEqual(ring.completions(), [])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// Tarwin §10.5 rule 2 with §16.2: signal waits for an event pair may be
  /// submitted through a port ring. A user signal written on one end and
  /// PEER_CLOSED from that end's close complete in the ring through the
  /// other end, with no system call made to rearm either wait.
  func testEventPairWaitsSubmittedThroughTheRingCompleteInTheRing() {
    let host = Host(channels: 1)
    var ring = RingProcess(host)
    let made = ring.observers.call(TarwinCall.eventPairCreate, [])
    XCTAssertEqual(made.status, 0)
    let first = made.first
    let second = made.second

    ring.wait(second, mask: TarwinSignal.user0, .once, key: 42)
    ring.wait(second, mask: TarwinSignal.peerClosed, .once, key: 43)
    XCTAssertEqual(ring.completions(), [])

    ring.observers.signal(first, set: TarwinSignal.user0)
    XCTAssertEqual(
      ring.completions(), [Done(key: 42, error: 0, result: UInt64(TarwinSignal.user0))])
    ring.observers.close(first)
    XCTAssertEqual(
      ring.completions(), [Done(key: 43, error: 0, result: UInt64(TarwinSignal.peerClosed))])
    ring.observers.close(second)
  }

  /// A wait for a signal that is already asserted completes in the turn
  /// that carries it, and a repeating wait reports again after each report
  /// is read while the signal stays asserted, until it is cancelled.
  func testAnAssertedSignalCompletesInItsTurnAndARepeatingWaitReportsAgain() {
    let host = Host(channels: 1)
    var ring = RingProcess(host)
    let event = ring.observers.event()
    ring.observers.signal(event, set: TarwinSignal.user0)
    ring.wait(event, mask: TarwinSignal.user0, .once, key: 1)
    XCTAssertEqual(ring.user.enter(ring.port), 0)
    var record = RingRecord()
    guard case .transferred = ring.complete.pop(into: &record) else {
      return XCTFail("the asserted wait did not complete in its turn")
    }
    XCTAssertEqual(record.words[0], 1)

    ring.wait(event, mask: TarwinSignal.user0, .repeat, key: 2)
    let first = ring.completions()
    XCTAssertEqual(first.map(\.key), [2])
    XCTAssertEqual(first.map(\.error), [0])
    // Reading the report rearms the wait; the signal is still asserted.
    let second = ring.completions() + ring.completions()
    XCTAssertEqual(second.map(\.key).first, 2)

    XCTAssertEqual(ring.user.kernel.call(TarwinCall.portCancel, [ring.port, 2]).status, 0)
    ring.settle()
    let rest = ring.completions() + ring.completions()
    XCTAssertNotEqual(rest.last?.error, 0)
    XCTAssertEqual(ring.completions(), [])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// §9.3.2: the handle a submission names is checked in the submitting
  /// process as `Object.waitAsync` and `Timer.set` check theirs. A refused
  /// operation completes with its error under its key and arms nothing.
  func testARefusedSubmissionCompletesWithItsError() {
    let host = Host(channels: 1)
    var ring = RingProcess(host)
    let event = ring.observers.event()
    let plain = ring.observers.port()
    ring.wait(0xdead_0000, mask: 1, .once, key: 1)
    ring.set(0xdead_0000, at: 5, key: 2)
    ring.set(event, at: 5, key: 3)
    ring.set(plain, at: 5, key: 4)
    let seen = ring.completions()
    XCTAssertEqual(seen.map(\.key), [1, 2, 3, 4])
    XCTAssertEqual(seen.map(\.error), [2, 2, 3, 3])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
    XCTAssertEqual(ring.turnsOwed, 0)
  }

  /// A delivery holds an object's observer list and then takes the port, so
  /// a turn that holds the port never waits for the list: the submission
  /// stays in the ring, the port is owed a turn, and the next turn arms it.
  func testAWaitWhoseListIsHeldStaysInTheRingForTheNextTurn() {
    let host = Host(channels: 1)
    var ring = RingProcess(host)
    let event = ring.observers.event()
    var header: UnsafePointer<ObjectHeader>? = nil
    var lookup = host.context(ring.process, thread: 1)
    lookup.withWriter { table, lifecycle in
      if case .found(let grant) = table.reader.pinWithinEpoch(event, kind: 0, need: 0) {
        header = grant.header
        grant.drop { lifecycle.retire($0) }
      }
    }
    guard let header else { return XCTFail("the event has no header") }
    ring.observers.signal(event, set: TarwinSignal.user0)
    ring.wait(event, mask: TarwinSignal.user0, .once, key: 9)

    var during: [Done] = [Done(key: 0, error: 0, result: 0)]
    _ = host.observers.pointee.withList(for: header, retire: { _ in }) { _ in
      during = ring.completions()
    }
    XCTAssertEqual(during, [])
    XCTAssertGreaterThan(ring.turnsOwed, 0)
    XCTAssertEqual(ring.completions().map(\.key), [9])
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
  }

  /// §17.2: a timer armed through the ring completes in the ring at its
  /// deadline, and a periodic one reports again once its report was read.
  func testATimerArmedThroughTheRingFiresIntoTheRing() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host)
    let once = ring.timers.timer()
    let periodic = ring.timers.timer()
    ring.set(once, at: 2000, key: 5)
    ring.set(periodic, at: 3000, every: 500, key: 6)
    XCTAssertEqual(ring.completions(), [])
    XCTAssertFalse(host.timerPrograms.isEmpty)

    host.manualClock.store(1999, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions(), [])
    host.manualClock.store(2000, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions().map(\.key), [5])
    host.manualClock.store(3000, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions().map(\.key), [6])
    // The turn that sees the report read frees the arming to report again.
    ring.enter()
    host.manualClock.store(3500, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions().map(\.key), [6])
  }

  /// Arming an armed timer again through the ring replaces the arming: the
  /// replaced one completes as Cancelled, the new one at its own deadline.
  func testRearmingThroughTheRingCancelsTheEarlierArming() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host)
    let timer = ring.timers.timer()
    ring.set(timer, at: 2000, key: 1)
    ring.set(timer, at: 4000, key: 2)
    let replaced = ring.completions()
    XCTAssertEqual(replaced.map(\.key), [1])
    XCTAssertNotEqual(replaced.first?.error, 0)
    host.manualClock.store(2500, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions(), [])
    host.manualClock.store(4000, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions(), [Done(key: 2, error: 0, result: 1)])
  }

  /// A timer armed on another port is owed its Cancelled completion there,
  /// on a port the turn cannot lock under its own. The turn hands that
  /// arming over, the submission waits in the ring, and the timer is armed
  /// on the turn after the earlier arming has completed.
  func testATimerArmedOnAnotherPortIsReplacedOnTheNextTurn() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host)
    let timer = ring.timers.timer()
    let other = ring.timers.kernel.create()
    XCTAssertEqual(ring.timers.set(timer, at: 2000, port: other, key: 70), 0)

    ring.set(timer, at: 3000, key: 71)
    XCTAssertEqual(ring.completions(), [])
    XCTAssertGreaterThan(ring.turnsOwed, 0)
    let cancelled = ring.timers.take(other)
    XCTAssertEqual(cancelled.map(\.key), [70])
    XCTAssertNotEqual(cancelled.first?.error, 0)

    XCTAssertEqual(ring.completions(), [])
    host.manualClock.store(2000, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions(), [])
    XCTAssertEqual(ring.timers.take(other), [])
    host.manualClock.store(3000, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions().map(\.key), [71])
  }

  /// A fire holds a shard and then takes the port, so a turn never waits
  /// for the shard: the submission stays in the ring and a later turn arms
  /// the timer.
  func testATimerWhoseShardIsHeldStaysInTheRingForTheNextTurn() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host)
    let timer = ring.timers.timer()
    ring.set(timer, at: 2000, key: 8)
    var during: [Done] = [Done(key: 0, error: 0, result: 0)]
    for shard in 0..<host.timers.pointee.shardCount {
      host.timers.pointee.withShard(shard, earlier: { _, _ in }) { _ in
        during = ring.completions()
      }
      XCTAssertEqual(during, [])
    }
    XCTAssertGreaterThan(ring.turnsOwed, 0)
    XCTAssertEqual(ring.completions(), [])
    host.manualClock.store(2000, ordering: .relaxed)
    ring.timers.fire()
    XCTAssertEqual(ring.completions().map(\.key), [8])
  }

  /// Turns that arm waits and timers run against another CPU's signal
  /// changes, deliveries and timer fires on the same objects and the same
  /// port. Whichever order the locks are wanted in, nobody waits for ever
  /// and every submission completes exactly once.
  func testTurnsAndDeliveriesOnOtherCPUsNeverWaitForEachOther() {
    let host = Host(channels: 1, portCapacity: 16)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host)
    let event = ring.observers.event()
    let timer = ring.timers.timer()
    let process = SendableProcess(ring.process)
    let stop = Atomic<Bool>(false)
    let other = Thread {
      var signals = ObserverKernel(host, process.state, thread: 1)
      let timers = TimerKernel(host, process.state, thread: 1)
      while !stop.load(ordering: .relaxed) {
        signals.signal(event, set: TarwinSignal.user0)
        signals.signal(event, clear: TarwinSignal.user0)
        host.manualClock.add(10, ordering: .relaxed)
        timers.fire()
        while timers.context.settle() != 0 {}
      }
      stop.store(false, ordering: .relaxed)
    }
    other.start()
    var waits: [UInt64: Int] = [:]
    var fires: [UInt64: Int] = [:]
    let rounds: UInt64 = 300
    for round in 1...rounds {
      ring.wait(event, mask: TarwinSignal.user0, .once, key: round)
      ring.set(timer, at: host.manualClock.load(ordering: .relaxed) + 5, key: rounds + round)
      var open = 2
      let limit = Date().addingTimeInterval(20)
      while open > 0 {
        for done in ring.completions() {
          if done.key <= rounds { waits[done.key, default: 0] += 1 } else {
            fires[done.key, default: 0] += 1
          }
          open -= 1
        }
        if Date() > limit { break }
      }
      if open > 0 {
        XCTFail("round \(round) never completed")
        break
      }
    }
    stop.store(true, ordering: .relaxed)
    while stop.load(ordering: .relaxed) { usleep(100) }
    XCTAssertEqual(waits.count, Int(rounds))
    XCTAssertEqual(fires.count, Int(rounds))
    XCTAssertTrue(waits.values.allSatisfy { $0 == 1 })
    XCTAssertTrue(fires.values.allSatisfy { $0 == 1 })
  }

  /// §17.2 rule 2: a wake source needs the entitlement through the ring as
  /// through the call.
  func testAWakeTimerThroughTheRingNeedsTheEntitlement() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var ring = RingProcess(host)
    let timer = ring.timers.timer(clock: .boot)
    let wake = PortSubmissionFrame(
      key: 3, opcode: PortSubmissionOpcode.timerSet.rawValue, object: timer, deadline: 0,
      argument0: 5000, argument3: 1)
    ring.push(wake)
    XCTAssertEqual(ring.completions().map(\.error), [5])
    XCTAssertNil(host.timers.pointee.nextWakeBoot)
    host.wakeEntitled.store(true, ordering: .relaxed)
    ring.push(wake)
    XCTAssertEqual(ring.completions(), [])
    XCTAssertEqual(host.timers.pointee.nextWakeBoot, 5000)
  }
}
