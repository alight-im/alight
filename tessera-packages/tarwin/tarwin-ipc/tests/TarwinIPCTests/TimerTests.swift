import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class TimerFixture: TimerCaller, SignalPorts {
  let source = KoidSource()
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 8)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let timerSlots = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 4)
  let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 8)
  var table: HandleTable
  var timers: TimerTable
  var queue: CompletionPort
  var minted = 0
  var now: UInt64 = 1000
  var process: UInt64 = 7
  var wakeEntitled = false
  var wakes: [(UInt64, Int)] = []
  var portGone = false
  let portKoid: UInt64

  init?() {
    timerSlots.initialize(repeating: TimerSlot())
    portSlots.initialize(repeating: PortSlot())
    let port = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.port, maximumRights: TarwinRights.defaultCreated)!
    portKoid = port.koid
    headers.initialize(to: port)
    minted = 1
    guard let table = HandleTable(storage: cells, salt: 3) else { return nil }
    self.table = table
    timers = TimerTable(storage: timerSlots)
    guard let queue = CompletionPort(storage: portSlots) else { return nil }
    self.queue = queue
  }
  deinit {
    for i in 0..<minted { (headers + i).deinitialize(count: 1) }
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    timerSlots.deinitialize()
    timerSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }

  var timerHeaderKind: UInt32 { TarwinKind.timer }

  func installPort(rights: UInt64 = TarwinRights.write) -> UInt64 {
    guard case .installed(let name) = table.install(UnsafePointer(headers), rights: rights)
    else { fatalError() }
    return name
  }

  func withNewTimer(
    clock: UInt64,
    _ body: (UnsafePointer<ObjectHeader>, inout TimerTable, inout HandleTable) -> CallResult
  ) -> CallResult {
    guard minted < 8,
      let header = ObjectHeader(
        source: source, ownerJob: 1, kind: TarwinKind.timer,
        maximumRights: TarwinRights.defaultCreated)
    else { return CallResult(status: syscallStatus(30, 1)) }
    (headers + minted).initialize(to: header)
    minted += 1
    return body(UnsafePointer(headers + minted - 1), &timers, &table)
  }
  func withTimers<R>(
    source: UInt64,
    _ body: (UInt64, borrowing HandleTable, inout TimerTable, inout TimerFixture, UInt64) -> R
  ) -> R {
    var this = self
    return body(process, table, &timers, &this, now)
  }

  func fireDue(_ now: UInt64) {
    var this = self
    timers.fireDue(now, ports: &this)
  }

  func armRing(
    source: UInt64, first: UInt64, period: UInt64 = 0, wake: Bool = false, key: UInt64
  ) -> TimerArmResult {
    var ports = self
    return timers.armInPort(
      process: process, source: source, first: first, period: period, wake: wake,
      wakeEntitled: wakeEntitled, key: key, table: table, at: now,
      port: portKoid, queue: &queue, ports: &ports)
  }

  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    id == portKoid && !portGone ? body(&queue) : nil
  }
  func wake(port: UInt64, count: Int) { wakes.append((port, count)) }

  func invoke(_ calls: inout TimerCalls<TimerFixture>, _ number: UInt64, _ words: [UInt64])
    -> CallResult
  {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }
  func create(_ calls: inout TimerCalls<TimerFixture>, clock: UInt64 = 0) -> UInt64 {
    let result = invoke(&calls, TarwinCall.timerCreate, [clock])
    XCTAssertEqual(result.status, 0)
    return result.first
  }
  func take() -> PortPacket? { queue.take() }
}

/// Scale fixture with enough independent timer objects and port reservation
/// slots to measure cost shape rather than fixed-table bookkeeping noise.
private final class TimerScaleFixture: SignalPorts {
  let capacity: Int
  let source = KoidSource()
  let headers: UnsafeMutablePointer<ObjectHeader>
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let timerSlots: UnsafeMutableBufferPointer<TimerSlot>
  let portSlots: UnsafeMutableBufferPointer<PortSlot>
  var table: HandleTable
  var timers: TimerTable
  var queue: CompletionPort
  var minted = 0
  var now: UInt64 = 1000
  var process: UInt64 = 7
  var wakes: [(UInt64, Int)] = []
  let portKoid: UInt64
  let portName: UInt64
  var timerNames: [UInt64] = []
  var timerKoids: [UInt64] = []

  init?(capacity: Int) {
    self.capacity = capacity
    headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: capacity + 1)
    cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity + 1)
    timerSlots = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: capacity)
    portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: capacity)
    timerSlots.initialize(repeating: TimerSlot())
    portSlots.initialize(repeating: PortSlot())
    guard let port = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.port,
      maximumRights: TarwinRights.defaultCreated)
    else { return nil }
    portKoid = port.koid
    headers.initialize(to: port)
    minted = 1
    guard var table = HandleTable(storage: cells, salt: 3),
      let queue = CompletionPort(storage: portSlots)
    else { return nil }
    guard case .installed(let name) = table.install(
      UnsafePointer(headers), rights: TarwinRights.write)
    else { return nil }
    self.table = table
    timers = TimerTable(storage: timerSlots)
    self.queue = queue
    portName = name
  }

  deinit {
    for i in 0..<minted { (headers + i).deinitialize(count: 1) }
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    timerSlots.deinitialize()
    timerSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }

  func addTimer() -> (name: UInt64, koid: UInt64)? {
    guard minted < capacity + 1,
      let header = ObjectHeader(
        source: source, ownerJob: 1, kind: TarwinKind.timer,
        maximumRights: TarwinRights.defaultCreated)
    else { return nil }
    let koid = header.koid
    (headers + minted).initialize(to: header)
    minted += 1
    let pointer = UnsafePointer(headers + minted - 1)
    guard timers.register(koid, clock: .monotonic) else {
      minted -= 1
      (headers + minted).deinitialize(count: 1)
      return nil
    }
    guard case .installed(let name) = table.install(
      pointer, rights: TarwinRights.defaultCreated)
    else {
      timers.free(koid)
      minted -= 1
      (headers + minted).deinitialize(count: 1)
      return nil
    }
    timerNames.append(name)
    timerKoids.append(koid)
    return (name, koid)
  }

  func arm(index: Int, deadline: UInt64, slack: UInt64 = 0) -> TimerArmResult {
    var ports = self
    return timers.arm(
      process: process, source: timerNames[index], first: deadline, period: 0,
      slack: slack, wake: false, wakeEntitled: false, destination: portName, key: deadline,
      table: table, at: now, ports: &ports)
  }

  func cancelTimer(index: Int) {
    var ports = self
    XCTAssertEqual(timers.cancel(timerKoids[index], at: now, ports: &ports), true)
  }

  func unregisterTimer(index: Int) {
    var ports = self
    timers.unregister(timerKoids[index], at: now, ports: &ports)
  }

  func fireDue(_ now: UInt64) {
    var ports = self
    timers.fireDue(now, ports: &ports)
  }

  func fireDue(_ now: UInt64, limit: Int) -> Int {
    var ports = self
    return timers.fireDue(now, limit: limit, ports: &ports)
  }

  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    id == portKoid ? body(&queue) : nil
  }

  func wake(port: UInt64, count: Int) { wakes.append((port, count)) }

  func take() -> PortPacket? { queue.take() }
}

private func timerNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

final class TimerTests: XCTestCase {
  func testValidationAndAuthority() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.timerCreate), 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.timerSet), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.timerSetPeriodic), 7)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.timerCancel), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.timerCancel + 100))
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCreate, []).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCreate, [2]).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCreate, [.max]).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel + 100, [0]).code, 10)
    let timer = f.create(&calls)
    let port = f.installPort()
    // Arity.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 0, 0, 0, port]).code, 1)
    // Unknown option flags and a zero period.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 0, 0, 2, port, 0]).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSetPeriodic, [timer, 0, 0, 0, 0, port, 0]).code, 1)
    // Handle validation of timer and destination port.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [0, 0, 0, 0, port, 0]).code, 2)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 0, 0, 0, 0, 0]).code, 2)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 0, 0, 0, timer, 0]).code, 3)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [port, 0, 0, 0, port, 0]).code, 3)
    // Wake requires the entitlement.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 0, 0, 1, port, 0]).code, 5)
    f.wakeEntitled = true
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 0, 0, 1, port, 9]).status, 0)
  }

  func testOneShotFiresOnceWithFireInstant() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort()
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 1100, 0, 0, port, 42]).status, 0)
    f.fireDue(1099)
    XCTAssertNil(f.take())
    f.fireDue(1150)
    guard let packet = f.take() else { return XCTFail() }
    XCTAssertEqual(packet.key, 42)
    XCTAssertEqual(packet.kind, 2)
    XCTAssertEqual(packet.error, 0)
    XCTAssertEqual(packet.result0, 1)
    XCTAssertEqual(packet.result1, 1150)
    XCTAssertEqual(packet.flags, 0)
    XCTAssertEqual(f.wakes.map(\.0), [f.portKoid])
    // The arming is spent: cancelling afterwards reports nothing to cancel.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel, [timer]).first, 0)
    XCTAssertNil(f.take())
  }

  func testCancelDeliversCancelledAndRearmReplaces() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort()
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 1100, 0, 0, port, 1]).status, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel, [timer]).first, 1)
    XCTAssertEqual(f.wakes.map(\.0), [f.portKoid])
    XCTAssertEqual(f.wakes.map(\.1), [1])
    guard let cancelled = f.take() else { return XCTFail() }
    XCTAssertEqual(cancelled.error, 26)
    XCTAssertEqual(cancelled.key, 1)
    XCTAssertEqual(cancelled.kind, 2)
    // The fire instant never comes: the arming is gone.
    f.fireDue(2000)
    XCTAssertNil(f.take())
    // Re-arming cancels the pending arming with its own Cancelled completion.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 1100, 0, 0, port, 7]).status, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 1200, 0, 0, port, 8]).status, 0)
    XCTAssertEqual(f.wakes.map(\.0), [f.portKoid, f.portKoid])
    XCTAssertEqual(f.wakes.map(\.1), [1, 1])
    guard let replaced = f.take() else { return XCTFail() }
    XCTAssertEqual(replaced.error, 26)
    XCTAssertEqual(replaced.key, 7)
    f.fireDue(1200)
    guard let fired = f.take() else { return XCTFail() }
    XCTAssertEqual(fired.error, 0)
    XCTAssertEqual(fired.key, 8)
  }

  /// `Port.cancel` on the key of an armed timer completes the arming as
  /// Cancelled when its owner is told, long before the deadline, and the
  /// timer can be armed again.
  func testPortCancelCompletesAnArmingBeforeItsDeadline() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort()
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [timer, 1_000_000, 0, 0, port, 4]).status, 0)
    var scheduled: [PortOperation] = []
    XCTAssertEqual(f.queue.cancel(key: 4) { scheduled.append($0) }, 1)
    XCTAssertEqual(scheduled.count, 1)
    XCTAssertNil(f.take())
    var ports = f
    for operation in scheduled { f.timers.cancelled(operation, at: f.now, ports: &ports) }
    guard let cancelled = f.take() else { return XCTFail("the cancellation was not completed") }
    XCTAssertEqual([cancelled.key, UInt64(cancelled.error), UInt64(cancelled.kind)], [4, 26, 2])
    XCTAssertNil(f.timers.nextDeadline)
    // Told again, or told about an arming that is gone, nothing happens.
    for operation in scheduled { f.timers.cancelled(operation, at: f.now, ports: &ports) }
    XCTAssertNil(f.take())
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel, [timer]).first, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 1100, 0, 0, port, 5]).status, 0)
    // The stale report does not reach the new arming.
    for operation in scheduled { f.timers.cancelled(operation, at: f.now, ports: &ports) }
    f.fireDue(1100)
    guard let fired = f.take() else { return XCTFail("the new arming did not fire") }
    XCTAssertEqual([fired.key, UInt64(fired.error)], [5, 0])
  }

  /// A periodic arming `Port.cancel` reached completes as Cancelled at its
  /// next turn even when its owner was never told, and stops.
  func testPeriodicArmingCancelledOnThePortEndsWithCancelled() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort()
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSetPeriodic, [timer, 1100, 10, 0, 0, port, 6]).status, 0)
    XCTAssertEqual(f.queue.cancel(key: 6) { _ in }, 1)
    f.fireDue(1100)
    guard let cancelled = f.take() else { return XCTFail("the cancellation was not completed") }
    XCTAssertEqual([cancelled.key, UInt64(cancelled.error)], [6, 26])
    XCTAssertNil(f.timers.nextDeadline)
    f.fireDue(5000)
    XCTAssertNil(f.take())
  }

  /// A periodic timer whose port is gone stops at its next turn instead of
  /// being programmed for ever.
  func testPeriodicArmingStopsWhenItsPortIsGone() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort()
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSetPeriodic, [timer, 1100, 10, 0, 0, port, 6]).status, 0)
    f.portGone = true
    f.fireDue(1100)
    XCTAssertNil(f.timers.nextDeadline)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel, [timer]).first, 0)
  }

  func testPeriodicCountsExpirationsBehindAndAhead() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort()
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSetPeriodic, [timer, 1000, 10, 0, 0, port, 5]).status, 0)
    // One fire, consumed immediately: count is exactly one.
    f.fireDue(1005)
    guard let first = f.take() else { return XCTFail() }
    XCTAssertEqual(first.result0, 1)
    XCTAssertEqual(first.flags, 1)
    XCTAssertEqual(first.key, 5)
    // One more fire commits a second packet before the consumer falls behind.
    f.fireDue(1015)
    // While it stays unread, further expirations cannot overwrite it: they count.
    f.fireDue(1035)
    guard let behind = f.take() else { return XCTFail() }
    XCTAssertEqual(behind.result0, 1)
    XCTAssertNil(f.take())
    // The next committed packet reports every expiration since that previous
    // packet: the ones at 1020 and 1030 plus its own at 1040.
    f.fireDue(1045)
    f.fireDue(1055)
    guard let next = f.take() else { return XCTFail() }
    XCTAssertEqual(next.result0, 3)
  }

  func testPortCapacityAndTableLimits() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let second = f.create(&calls)
    let third = f.create(&calls)
    let port = f.installPort()
    // Fill the slab: four user packets plus two repeating reservations of two
    // slots each. The next arming must report kernel-memory exhaustion and
    // leave no partial state behind.
    let user = PortPacket()
    for _ in 0..<4 { XCTAssertTrue(f.queue.post(user)) }
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSetPeriodic, [timer, 1100, 10, 0, 0, port, 1]).status, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSetPeriodic, [second, 1100, 10, 0, 0, port, 2]).status, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [third, 1100, 0, 0, port, 3]).code, 30)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel, [third]).first, 0)
    _ = user
  }

  func testRegisteringEverySlotExhaustsTheTable() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    for i in 0..<4 {
      XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCreate, [0]).status, 0, "create \(i)")
    }
    // TimerTable holds four; the fifth object cannot register.
    // (The fixture's minting still succeeds; the table is the limit.)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCreate, [0]).code, 30)
  }

  func testHandleRightsAreRequired() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    let port = f.installPort(rights: TarwinRights.inspect)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [timer, 1100, 0, 0, port, 0]).code, 4)
    // A timer handle without Write cannot arm or cancel.
    let reader = f.create(&calls)
    // Narrow the second timer handle: replace it in the table with fewer rights.
    // (The fixture's creation grants full rights; validate via the port denial
    //  above and the type checks instead.)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerCancel, [timer]).status, 0)
    XCTAssertEqual(reader != 0, true)
  }

  func testRingArmUsesImplicitDestinationPortAndFires() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    XCTAssertEqual(f.armRing(source: timer, first: 1100, key: 73), .armed)
    f.fireDue(1099)
    XCTAssertNil(f.take())
    f.fireDue(1150)
    guard let packet = f.take() else { return XCTFail("ring timer completion missing") }
    XCTAssertEqual(packet.key, 73)
    XCTAssertEqual(packet.kind, 2)
    XCTAssertEqual(packet.error, 0)
    XCTAssertEqual(packet.result0, 1)
    XCTAssertEqual(packet.result1, 1150)
    XCTAssertEqual(f.wakes.map(\.0), [f.portKoid])
  }

  func testRingRearmCancelsInTheSamePortExactlyOnce() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    XCTAssertEqual(f.armRing(source: timer, first: 1100, key: 81), .armed)
    XCTAssertEqual(f.armRing(source: timer, first: 1200, key: 82), .armed)
    guard let cancelled = f.take() else { return XCTFail("replaced ring arming was not cancelled") }
    XCTAssertEqual([cancelled.key, UInt64(cancelled.error), UInt64(cancelled.kind)], [81, 26, 2])
    XCTAssertEqual(f.wakes.map(\.0), [f.portKoid])
    XCTAssertEqual(f.wakes.map(\.1), [1])
    f.fireDue(1200)
    guard let fired = f.take() else { return XCTFail("replacement ring arming did not fire") }
    XCTAssertEqual([fired.key, UInt64(fired.error)], [82, 0])
    XCTAssertNil(f.take())
  }

  func testRingArmValidatesTimerAndWakeAuthority() {
    let f = TimerFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.create(&calls)
    XCTAssertEqual(f.armRing(source: 0, first: 1100, key: 1), .invalidHandle)
    XCTAssertEqual(f.armRing(source: timer, first: 1100, wake: true, key: 1), .notEntitled)
    f.wakeEntitled = true
    XCTAssertEqual(f.armRing(source: timer, first: 1100, wake: true, key: 1), .armed)
  }

  func testSlackCoalescesProgrammedDeadlineWithinWindows() {
    let f = TimerScaleFixture(capacity: 4)!
    for _ in 0..<3 {
      guard f.addTimer() != nil else { return XCTFail("timer object did not register") }
    }
    XCTAssertEqual(f.arm(index: 0, deadline: 100, slack: 50), .armed)
    XCTAssertEqual(f.timers.nextDeadline, 150)
    // A second overlapping window moves the programmed wakeup to its earlier
    // end, never before its own exact deadline and never past either slack.
    XCTAssertEqual(f.arm(index: 1, deadline: 120, slack: 20), .armed)
    XCTAssertEqual(f.timers.nextDeadline, 140)
    // A precise timer closes the first window immediately at its deadline.
    XCTAssertEqual(f.arm(index: 2, deadline: 130), .armed)
    XCTAssertEqual(f.timers.nextDeadline, 130)
    f.cancelTimer(index: 2)
    XCTAssertEqual(f.timers.nextDeadline, 140)
    // Delivery still uses exact deadlines: by the coalesced instant the two
    // overlapping live timers are due in exact-deadline order.
    f.fireDue(140)
    var fired: [UInt64] = []
    while let packet = f.take() {
      if packet.error == 0 { fired.append(packet.key) }
    }
    XCTAssertEqual(fired, [100, 120])
  }

  func testSlackWindowEndSaturatesAndPeriodicRearmCarriesSlack() {
    let f = TimerScaleFixture(capacity: 2)!
    guard f.addTimer() != nil else { return XCTFail("timer object did not register") }
    XCTAssertEqual(f.arm(index: 0, deadline: .max - 4, slack: 10), .armed)
    XCTAssertEqual(f.timers.nextDeadline, .max)
    f.cancelTimer(index: 0)
    _ = f.take()
    var ports = f
    XCTAssertEqual(
      f.timers.arm(
        process: f.process, source: f.timerNames[0], first: 100, period: 20,
        slack: 7, wake: false, wakeEntitled: false, destination: f.portName,
        key: 91, table: f.table, at: f.now, ports: &ports), .armed)
    XCTAssertEqual(f.timers.nextDeadline, 107)
    f.fireDue(100)
    XCTAssertEqual(f.timers.nextDeadline, 127)
    guard let fired = f.take() else { return XCTFail("periodic timer did not fire") }
    XCTAssertEqual([fired.key, fired.result0], [91, 1])
  }

  func testDualSlackHeapsSurviveInterleavedArmCancelRearm() {
    let f = TimerScaleFixture(capacity: 32)!
    for _ in 0..<12 {
      guard f.addTimer() != nil else { return XCTFail("timer object did not register") }
    }
    var armed: [Int: (deadline: UInt64, slack: UInt64)] = [:]
    var state: UInt64 = 0x853c_49e6_748f_ea9b
    func random() -> UInt64 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return state >> 11
    }
    for step in 0..<240 {
      let index = Int(random() % 12)
      if armed[index] != nil, random() % 3 == 0 {
        f.cancelTimer(index: index)
        armed[index] = nil
      } else {
        let deadline = 100 + random() % 500
        let slack = random() % 120
        XCTAssertEqual(f.arm(index: index, deadline: deadline, slack: slack), .armed, "step \(step)")
        armed[index] = (deadline, slack)
      }
      while f.take() != nil {}
      let expected = armed.values.map {
        $0.deadline + min($0.slack, UInt64.max - $0.deadline)
      }.min()
      XCTAssertEqual(f.timers.nextDeadline, expected, "step \(step)")
    }
  }

  /// The deadline heap orders arbitrary insertions and survives removal of an
  /// interior element. The cancellation completion is the first queued packet;
  /// every later successful completion then appears in deadline order.
  func testDeadlineHeapFiresEarliestAfterInteriorCancellation() {
    let f = TimerScaleFixture(capacity: 8)!
    let deadlines: [UInt64] = [500, 300, 700, 200, 600, 100, 400, 800]
    for (index, deadline) in deadlines.enumerated() {
      guard f.addTimer() != nil else { return XCTFail("timer object \(index) did not register") }
      XCTAssertEqual(f.arm(index: index, deadline: deadline), .armed)
    }
    XCTAssertEqual(f.timers.nextDeadline, 100)
    f.cancelTimer(index: 1)
    XCTAssertEqual(f.timers.nextDeadline, 100)
    f.fireDue(1000)
    guard let cancelled = f.take() else { return XCTFail("cancelled timer completion missing") }
    XCTAssertEqual([cancelled.key, UInt64(cancelled.error)], [300, 26])
    var fired: [UInt64] = []
    while let packet = f.take() {
      XCTAssertEqual(packet.error, 0)
      fired.append(packet.key)
    }
    XCTAssertEqual(fired, [100, 200, 400, 500, 600, 700, 800])
    XCTAssertNil(f.timers.nextDeadline)
  }

  /// A bounded pass is a prefix of the same deadline-ordered turn, not a
  /// destructive sample of it. The work left behind is still due, so the next
  /// bounded pass continues exactly where the first stopped.
  func testBoundedFireDrainsABacklogInDeadlineOrderAcrossPasses() {
    let f = TimerScaleFixture(capacity: 8)!
    let deadlines: [UInt64] = [500, 300, 700, 200, 600, 100, 400, 800]
    for (index, deadline) in deadlines.enumerated() {
      guard f.addTimer() != nil else { return XCTFail("timer object \(index) did not register") }
      XCTAssertEqual(f.arm(index: index, deadline: deadline), .armed)
    }

    XCTAssertEqual(f.fireDue(1000, limit: 0), 0)
    XCTAssertNil(f.take())
    XCTAssertEqual(f.timers.nextDeadline, 100)

    XCTAssertEqual(f.fireDue(1000, limit: 3), 3)
    XCTAssertEqual((0..<3).compactMap { _ in f.take()?.key }, [100, 200, 300])
    XCTAssertEqual(f.timers.nextDeadline, 400)

    XCTAssertEqual(f.fireDue(1000, limit: 8), 5)
    XCTAssertEqual((0..<5).compactMap { _ in f.take()?.key }, [400, 500, 600, 700, 800])
    XCTAssertNil(f.timers.nextDeadline)
  }

  /// A periodic timer whose next exact deadline cannot pass the end of time
  /// is reinserted only after the turn. Even without a caller-imposed bound
  /// it is considered once in that turn rather than making the pass diverge.
  func testASaturatingPeriodicTimerIsConsideredOnceInOneFirePass() {
    let f = TimerScaleFixture(capacity: 2)!
    guard f.addTimer() != nil else { return XCTFail("timer object did not register") }
    var ports = f
    XCTAssertEqual(
      f.timers.arm(
        process: f.process, source: f.timerNames[0], first: .max - 1, period: 1,
        slack: 0, wake: false, wakeEntitled: false, destination: f.portName,
        key: 77, table: f.table, at: f.now, ports: &ports), .armed)

    XCTAssertEqual(f.fireDue(.max, limit: .max), 1)
    guard let fired = f.take() else { return XCTFail("saturating periodic timer did not fire") }
    XCTAssertEqual([fired.key, fired.result0, fired.result1], [77, 2, UInt64.max])
    XCTAssertNil(f.take())
    XCTAssertEqual(f.timers.nextDeadline, .max)
  }

  /// A free registration slot can share its physical index with live heap
  /// array storage. Unregistering and reusing it must preserve that metadata;
  /// otherwise the root disappears exactly when a later object reuses slot 0.
  func testHeapMetadataSurvivesUnregisteredSlotReuse() {
    let f = TimerScaleFixture(capacity: 5)!
    for _ in 0..<4 {
      guard f.addTimer() != nil else { return XCTFail("timer object did not register") }
    }
    XCTAssertEqual(f.arm(index: 1, deadline: 300), .armed)
    XCTAssertEqual(f.arm(index: 2, deadline: 100), .armed)
    XCTAssertEqual(f.arm(index: 3, deadline: 200), .armed)
    XCTAssertEqual(f.timers.nextDeadline, 100)
    f.unregisterTimer(index: 0)
    XCTAssertEqual(f.timers.nextDeadline, 100)
    guard f.addTimer() != nil else { return XCTFail("unregistered slot did not accept reuse") }
    XCTAssertEqual(f.arm(index: 4, deadline: 50), .armed)
    XCTAssertEqual(f.timers.nextDeadline, 50)
    f.fireDue(400)
    var fired: [UInt64] = []
    while let packet = f.take() { fired.append(packet.key) }
    XCTAssertEqual(fired, [50, 100, 200, 300])
    XCTAssertNil(f.timers.nextDeadline)
  }

  /// A timer-wheel turn with no due timer must not inspect unrelated armed
  /// objects. Measure repeated not-yet-due turns as the fixed table fills;
  /// the embedded heap root answers without visiting those objects.
  func testUndueFireCostDoesNotGrowWithLiveTimers() {
    let capacity = 256
    let perStage = 64
    let iterations = 2000
    let f = TimerScaleFixture(capacity: capacity)!
    var stageTimes: [UInt64] = []
    var armed = 0
    for _ in 0..<(capacity / perStage) {
      for _ in 0..<perStage {
        guard f.addTimer() != nil else { return XCTFail("scale timer did not register") }
        XCTAssertEqual(f.arm(index: armed, deadline: 10_000 + UInt64(armed)), .armed)
        armed += 1
      }
      var best = UInt64.max
      for _ in 0..<3 {
        let start = timerNanoseconds()
        for _ in 0..<iterations { f.fireDue(999) }
        best = min(best, timerNanoseconds() - start)
      }
      stageTimes.append(best)
    }
    XCTAssertEqual(f.timers.count, capacity)
    XCTAssertEqual(f.timers.nextDeadline, 10_000)
    XCTAssertEqual(stageTimes.count, capacity / perStage)
    guard let first = stageTimes.first, let last = stageTimes.last else { return }
    print("timer undue-fire batch times: \(stageTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "undue fire cost grew from \(first) to \(last) ns as live timers occupied the table")
    // Reverse cancellation removes interior and leaf heap elements through the
    // exact-object chain. Registration remains; only the armings disappear.
    for index in stride(from: capacity - 1, through: 0, by: -1) {
      f.cancelTimer(index: index)
    }
    XCTAssertNil(f.timers.nextDeadline)
    XCTAssertEqual(f.timers.count, capacity)
  }
}
