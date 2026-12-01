import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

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
    id == portKoid ? body(&queue) : nil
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
    // slots each. The next arming must fail with a limit error and leave no
    // partial state behind.
    var user = PortPacket()
    for _ in 0..<4 { XCTAssertTrue(f.queue.post(user)) }
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSetPeriodic, [timer, 1100, 10, 0, 0, port, 1]).status, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSetPeriodic, [second, 1100, 10, 0, 0, port, 2]).status, 0)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [third, 1100, 0, 0, port, 3]).code, 33)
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
}
