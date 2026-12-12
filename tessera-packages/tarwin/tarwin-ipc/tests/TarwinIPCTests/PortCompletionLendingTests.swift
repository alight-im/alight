import TarwinABI
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinSched
import XCTest

/// A sleep scheduler probe. It records enrollment and parks, and can refuse
/// enrollment so the atomic rollback of the lending record is observable.
private struct LendingSleepProbe: PortWaitScheduler {
  typealias Ticket = Int
  var enrolled = 0
  var parked = 0
  var passed = 0
  var failEnrollment = false
  var end = PortWaitEnd.woken

  mutating func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Int? {
    guard !failEnrollment else { return nil }
    enrolled += 1
    return enrolled
  }

  mutating func enrollWaiter(
    named name: UInt64, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Int? {
    unsafe enrollWaiter(on: port, deadline: deadline, now: now)
  }

  mutating func parkWaiter(_ ticket: Int) -> PortWaitEnd {
    parked += 1
    return end
  }

  mutating func passWake(_ ticket: Int) { passed += 1 }
}

/// A scheduler boundary with a real propagation graph and explicit thread
/// classes. `effective` is what a thread would run at: its own class or the
/// highest inherited class the composition installed.
private final class LendingMachine: PortCompletionLendingMachine {
  var thread: UInt64
  var base: [UInt64: UInt8] = [:]
  var inherited: [UInt64: UInt8] = [:]
  private let graphStorage: UnsafeMutablePointer<WaitPropagation>
  private let edgeStorage: UnsafeMutableBufferPointer<WaitPropagationSlot>
  private let waiterIndex: UnsafeMutableBufferPointer<Int>
  private let ownerIndex: UnsafeMutableBufferPointer<Int>

  init(thread: UInt64, edges: Int = 16) {
    self.thread = thread
    edgeStorage = .allocate(capacity: edges)
    edgeStorage.initialize(repeating: WaitPropagationSlot())
    var buckets = 1
    while buckets < edges { buckets <<= 1 }
    waiterIndex = .allocate(capacity: buckets)
    waiterIndex.initialize(repeating: -1)
    ownerIndex = .allocate(capacity: buckets)
    ownerIndex.initialize(repeating: -1)
    graphStorage = .allocate(capacity: 1)
    graphStorage.initialize(
      to: WaitPropagation(
        storage: edgeStorage, waiterIndex: waiterIndex, ownerIndex: ownerIndex))
  }

  deinit {
    graphStorage.deinitialize(count: 1)
    graphStorage.deallocate()
    edgeStorage.deallocate()
    waiterIndex.deallocate()
    ownerIndex.deallocate()
  }

  func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R {
    body(&graphStorage.pointee, { base[$0] }, { thread, qos in
      inherited[thread] = qos
      return true
    })
  }

  func effective(_ thread: UInt64) -> UInt8 {
    max(base[thread] ?? 0, inherited[thread] ?? 0)
  }
}

/// Pinned lending-table storage beside one port header. The production
/// composition puts this storage in kernel memory; the host fixture uses
/// allocations only to pin it for the test process.
private final class LendingFixture {
  let machine: LendingMachine
  var lending: PortCompletionLending<LendingSleepProbe, LendingMachine>
  let waits: UnsafeMutablePointer<PortCompletionWaits>
  let header: UnsafeMutablePointer<ObjectHeader>
  private let workSlots: UnsafeMutableBufferPointer<PortCompletionWorkSlot>
  private let waiterSlots: UnsafeMutableBufferPointer<PortCompletionWaiterSlot>
  private let portSlots: UnsafeMutableBufferPointer<PortCompletionPortSlot>

  init(thread: UInt64, waiterSlots waiters: Int = 4, workSlots works: Int = 4, portSlots ports: Int = 2) {
    machine = LendingMachine(thread: thread)
    let workBuffer = UnsafeMutableBufferPointer<PortCompletionWorkSlot>.allocate(capacity: works)
    workSlots = workBuffer
    workSlots.initialize(repeating: PortCompletionWorkSlot())
    let waiterBuffer = UnsafeMutableBufferPointer<PortCompletionWaiterSlot>.allocate(capacity: waiters)
    waiterSlots = waiterBuffer
    waiterSlots.initialize(repeating: PortCompletionWaiterSlot())
    let portBuffer = UnsafeMutableBufferPointer<PortCompletionPortSlot>.allocate(capacity: ports)
    portSlots = portBuffer
    portSlots.initialize(repeating: PortCompletionPortSlot())
    waits = .allocate(capacity: 1)
    waits.initialize(
      to: PortCompletionWaits(works: workSlots, waiters: waiterSlots, ports: portSlots)!)
    lending = PortCompletionLending(base: LendingSleepProbe(), machine: machine, waits: waits)
    header = .allocate(capacity: 1)
    let ids = KoidSource()
    header.initialize(
      to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xff)!)
  }

  deinit {
    header.deinitialize(count: 1)
    header.deallocate()
    waits.deinitialize(count: 1)
    waits.deallocate()
    workSlots.deallocate()
    waiterSlots.deallocate()
    portSlots.deallocate()
  }

  var port: UInt64 { header.pointee.koid }
}

final class PortCompletionLendingTests: XCTestCase {
  private let waiter: UInt64 = 101
  private let otherWaiter: UInt64 = 102
  private let server: UInt64 = 201
  private let service: UInt64 = 301

  /// The waiting thread's class reaches the owner of the port operation for
  /// exactly the duration of its terminal park.
  func testABlockedWaiterLendsUntilParkEnds() {
    let f = LendingFixture(thread: waiter)
    f.machine.base = [waiter: SchedClass.interactive, server: SchedClass.background]
    XCTAssertEqual(
      f.lending.beginWork(port: f.port, source: service, operation: 1, owner: server), .done)

    let ticket = f.lending.enrollWaiter(on: f.header, deadline: .max, now: 10)
    XCTAssertNotNil(ticket)
    XCTAssertEqual(f.lending.base.enrolled, 1)
    XCTAssertEqual(f.machine.effective(server), SchedClass.interactive)
    XCTAssertEqual(f.waits.pointee.worker(for: waiter), server)

    if let ticket {
      XCTAssertEqual(f.lending.parkWaiter(ticket), .woken)
    }
    XCTAssertEqual(f.machine.effective(server), SchedClass.background)
    XCTAssertEqual(f.waits.pointee.waiterCount, 0)
  }

  /// A decorator around a handle-pinning scheduler must use the base pin
  /// scope rather than the default unpinned protocol implementation. The
  /// probe has no namespace, but this exercises the adapter and its lending
  /// record for the same enrollment contract.
  func testPinnedWaiterEnrollmentLendsThroughTheBasePinScope() {
    let f = LendingFixture(thread: waiter)
    f.machine.base = [waiter: SchedClass.interactive, server: SchedClass.background]
    f.lending.beginWork(port: f.port, source: service, operation: 1, owner: server)

    let outcome = f.lending.withPinnedWaiter(named: 7) { object, enroll in
      XCTAssertNil(object)
      return enroll(f.header, .max, 0)
    }
    guard case .pinned(let ticket) = outcome, let ticket else {
      return XCTFail("the pinned enrollment failed")
    }
    XCTAssertEqual(f.lending.base.enrolled, 1)
    XCTAssertEqual(f.machine.effective(server), SchedClass.interactive)
    XCTAssertEqual(f.lending.parkWaiter(ticket), .woken)
    XCTAssertEqual(f.machine.effective(server), SchedClass.background)
    XCTAssertEqual(f.waits.pointee.waiterCount, 0)
  }

  /// A base refusal inside the pin scope rolls the lending record back rather
  /// than leaving the thread registered as a waiter it never became.
  func testPinnedWaiterRollsBackWhenTheBaseRefuses() {
    let f = LendingFixture(thread: waiter)
    f.lending.base.failEnrollment = true

    let outcome = f.lending.withPinnedWaiter(named: 7) { _, enroll in
      enroll(f.header, .max, 0)
    }

    guard case .pinned(let ticket) = outcome else {
      return XCTFail("the pin scope itself was refused")
    }
    XCTAssertNil(ticket)
    XCTAssertEqual(f.waits.pointee.waiterCount, 0)
  }

  /// Passing a wake after a terminal park does not resurrect or duplicate the
  /// lending record: the woken thread is no longer blocked on the port.
  func testPassingAWakeDoesNotLendAfterTerminalPark() {
    let f = LendingFixture(thread: waiter)
    f.machine.base = [waiter: SchedClass.interactive, server: SchedClass.background]
    f.lending.beginWork(port: f.port, source: service, operation: 1, owner: server)
    guard let ticket = f.lending.enrollWaiter(on: f.header, deadline: .max, now: 0) else {
      return XCTFail("enrollment failed")
    }

    XCTAssertEqual(f.lending.parkWaiter(ticket), .woken)
    XCTAssertEqual(f.waits.pointee.waiterCount, 0)
    f.lending.passWake(ticket)
    XCTAssertEqual(f.lending.base.passed, 1)
    XCTAssertEqual(f.waits.pointee.waiterCount, 0)
    XCTAssertEqual(f.machine.effective(server), SchedClass.background)
  }

  /// Enrollment is atomic at the port lock: a base scheduler failure leaves
  /// neither a sleep ticket nor a lending record behind.
  func testAFailedBaseEnrollmentRollsTheLendingRecordBack() {
    let f = LendingFixture(thread: waiter)
    f.machine.base = [waiter: SchedClass.interactive, server: SchedClass.background]
    f.lending.beginWork(port: f.port, source: service, operation: 1, owner: server)
    f.lending.base.failEnrollment = true

    XCTAssertNil(f.lending.enrollWaiter(on: f.header, deadline: .max, now: 0))
    XCTAssertEqual(f.waits.pointee.waiterCount, 0)
    XCTAssertEqual(f.machine.effective(server), SchedClass.background)
  }

  /// Fixed lending storage fails closed before a base ticket is consumed.
  func testLendingStorageExhaustionConsumesNoBaseTicket() {
    let f = LendingFixture(thread: waiter, waiterSlots: 1)
    f.machine.base = [waiter: SchedClass.interactive, otherWaiter: SchedClass.normal]
    XCTAssertNotNil(f.lending.enrollWaiter(on: f.header, deadline: .max, now: 0))
    XCTAssertEqual(f.lending.base.enrolled, 1)

    f.machine.thread = otherWaiter
    XCTAssertNil(f.lending.enrollWaiter(on: f.header, deadline: .max, now: 1))
    XCTAssertEqual(f.lending.base.enrolled, 1, "no second base ticket was consumed")
    XCTAssertEqual(f.waits.pointee.waiterCount, 1)
  }

  /// The explicit work boundary releases ownership without ending the
  /// operation's pairing semantics for other operations.
  func testTheWorkBoundaryAndOwnerReleaseDriveTheSamePinnedTable() {
    let f = LendingFixture(thread: waiter)
    let secondServer: UInt64 = 202
    f.machine.base = [
      waiter: SchedClass.interactive,
      server: SchedClass.background,
      secondServer: SchedClass.background,
    ]
    XCTAssertEqual(
      f.lending.beginWork(port: f.port, source: service, operation: 1, owner: server), .done)
    XCTAssertEqual(
      f.lending.beginWork(port: f.port, source: service, operation: 2, owner: secondServer), .done)
    guard let ticket = f.lending.enrollWaiter(on: f.header, deadline: .max, now: 0) else {
      return XCTFail("enrollment failed")
    }

    // A newly recorded bare operation takes the lender from the crowded one,
    // so both owners make progress instead of the older operation collecting
    // every waiter that arrives.
    XCTAssertEqual(f.waits.pointee.worker(for: waiter), secondServer)
    XCTAssertEqual(f.lending.endWork(port: f.port, source: service, operation: 2), .done)
    XCTAssertEqual(f.waits.pointee.worker(for: waiter), server)
    XCTAssertEqual(f.machine.effective(server), SchedClass.interactive)

    XCTAssertEqual(f.lending.releaseOwner(server), 1)
    XCTAssertEqual(f.machine.effective(server), SchedClass.background)
    XCTAssertEqual(f.waits.pointee.owner(port: f.port, source: service, operation: 1), nil)
    _ = f.lending.parkWaiter(ticket)
  }
}
