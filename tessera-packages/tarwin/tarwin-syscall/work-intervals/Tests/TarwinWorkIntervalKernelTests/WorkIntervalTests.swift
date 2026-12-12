import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinSyscall
import TarwinWorkIntervalKernel
import XCTest

/// Tarwin §12.4 over the native call context: a WorkInterval object groups
/// threads whose work is charged to one periodic deadline, with handle type
/// and rights checked as for every object (§9.3).
final class WorkIntervalTests: XCTestCase {
  func testCreateMakesAWorkIntervalHandleWithItsDeclaredRights() {
    let host = Host()
    var client = Client(host)
    let made = client.create()
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(KernelWorkIntervalSpace.intervalRights, TarwinObjectRights.workIntervalCreated)
    XCTAssertNotEqual(made.first, 0)
    XCTAssertTrue(
      client.holds(
        made.first, TarwinKind.workInterval,
        TarwinRights.write | TarwinRights.manage | TarwinRights.inspect))
    XCTAssertTrue(client.holds(made.first, TarwinKind.workInterval, TarwinRights.transfer))
    XCTAssertFalse(client.holds(made.first, TarwinKind.thread, 0))
    XCTAssertEqual(host.intervals.pointee.intervalCount, 1)
  }

  func testAScheduledThreadJoinsAndLeavesOneInterval() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()

    XCTAssertEqual(client.join(interval, thread.name), 0)
    XCTAssertEqual(host.withInterval(thread.koid, { $0.containsMember(thread.koid) }), true)
    XCTAssertEqual(host.changes.last?.members, [thread.koid])

    // One thread works to one deadline at a time.
    let second = client.create().first
    XCTAssertEqual(client.join(second, thread.name), status(23))

    XCTAssertEqual(client.leave(interval, thread.name), 0)
    XCTAssertNil(host.withInterval(thread.koid, { _ in true }))
    XCTAssertEqual(host.departures, [thread.koid])
    XCTAssertEqual(client.leave(interval, thread.name), status(20))

    // After leaving it may join another group.
    XCTAssertEqual(client.join(second, thread.name), 0)
  }

  func testJoinRefusesAThreadTheSchedulerDoesNotKnow() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread(scheduled: false)
    XCTAssertEqual(client.join(interval, thread.name), status(23))
    XCTAssertNil(host.withInterval(thread.koid, { _ in true }))
  }

  func testMembershipCapacityIsBounded() {
    let host = Host(membersPerInterval: 2)
    var client = Client(host)
    let interval = client.create().first
    let first = client.thread()
    let second = client.thread()
    let third = client.thread()
    XCTAssertEqual(client.join(interval, first.name), 0)
    XCTAssertEqual(client.join(interval, second.name), 0)
    XCTAssertEqual(client.join(interval, third.name), status(33))
    XCTAssertNil(host.withInterval(third.koid, { _ in true }))
  }

  func testTypeThenRightsAreCheckedOnEveryCall() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()
    let notManage = client.duplicate(interval, rights: TarwinRights.write | TarwinRights.inspect)
    let notWrite = client.duplicate(interval, rights: TarwinRights.manage | TarwinRights.inspect)
    let threadNoManage = client.duplicate(thread.name, rights: TarwinRights.inspect)

    XCTAssertEqual(client.join(thread.name, thread.name), status(3))
    XCTAssertEqual(client.join(0x7777, thread.name), status(2))
    XCTAssertEqual(client.join(notManage, thread.name), status(4))
    XCTAssertEqual(client.join(interval, threadNoManage), status(4))
    XCTAssertEqual(client.begin(notWrite, start: 0, deadline: 2_000).status, status(4))
    XCTAssertEqual(client.complete(notWrite, epoch: 1), status(4))

    XCTAssertEqual(client.join(interval, thread.name), 0)
    let epoch = client.begin(interval, start: 0, deadline: 2_000).first
    XCTAssertEqual(client.leave(notManage, thread.name), status(4))
    XCTAssertEqual(client.complete(interval, epoch: epoch), 0)
  }

  func testBeginAndCompleteFollowTheIntervalState() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()
    XCTAssertEqual(client.join(interval, thread.name), 0)

    XCTAssertEqual(client.complete(interval, epoch: 1), status(23))
    XCTAssertEqual(client.begin(interval, start: 2_000, deadline: 2_000).status, status(1))
    XCTAssertEqual(client.begin(interval, start: 0, deadline: 0).status, status(1))
    let begun = client.begin(interval, start: 0, deadline: 2_000)
    XCTAssertEqual(begun.status, 0)
    XCTAssertNotEqual(begun.first, 0)
    XCTAssertEqual(host.intervals.pointee.activeCount, 1)
    XCTAssertEqual(client.begin(interval, start: 0, deadline: 3_000).status, status(23))
    XCTAssertEqual(client.complete(interval, epoch: 0), status(1))
    XCTAssertEqual(client.complete(interval, epoch: begun.first + 1), status(1))

    host.clock = 2_100
    XCTAssertEqual(client.complete(interval, epoch: begun.first), 0)
    XCTAssertEqual(host.intervals.pointee.activeCount, 0)
    XCTAssertEqual(client.complete(interval, epoch: begun.first), status(23))
  }

  func testAStartedIntervalCannotReachBackBeforeTheLastCompletion() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()
    XCTAssertEqual(client.join(interval, thread.name), 0)
    let first = client.begin(interval, start: 1_000, deadline: 2_000).first
    host.clock = 1_500
    XCTAssertEqual(client.complete(interval, epoch: first), 0)

    // A start before the completion is moved to it, so a deadline after the
    // completion remains valid.
    let second = client.begin(interval, start: 1_200, deadline: 1_600)
    XCTAssertEqual(second.status, 0)
    host.clock = 1_700
    XCTAssertEqual(client.complete(interval, epoch: second.first), 0)
    // A deadline at or before the floor is not.
    XCTAssertEqual(client.begin(interval, start: 1_200, deadline: 1_500).status, status(1))
  }

  func testSchedulerAccountingFeedsTheNextIntervalsBoostDecision() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()
    XCTAssertEqual(client.join(interval, thread.name), 0)

    let first = client.begin(interval, start: 1_000, deadline: 2_000).first
    var charge = host.charge(thread: thread.koid, from: 1_000, to: 1_500)
    XCTAssertTrue(charge.charged)
    XCTAssertFalse(charge.boost)
    host.clock = 1_500
    XCTAssertEqual(client.complete(interval, epoch: first), 0)

    // The first interval cost 500 reference units. In a 100-unit window the
    // group is behind almost at once, and the scheduler's charge says so.
    let second = client.begin(interval, start: 1_600, deadline: 1_700).first
    charge = host.charge(thread: thread.koid, from: 1_600, to: 1_610)
    XCTAssertTrue(charge.charged)
    XCTAssertTrue(charge.boost)
    XCTAssertEqual(host.withInterval(thread.koid, { $0.boostNeeded(thread.koid, now: 1_610) }), true)

    // Work of a thread outside the group and work of another epoch is not
    // the interval's.
    let outsider = client.thread()
    XCTAssertFalse(host.charge(thread: outsider.koid, from: 1_600, to: 1_700).charged)
    host.clock = 1_700
    XCTAssertEqual(client.complete(interval, epoch: second), 0)
    XCTAssertFalse(host.charge(thread: thread.koid, from: 1_700, to: 1_800).charged)
  }

  func testDestroyingAnIntervalEmptiesItAndReturnsItsSlotAfterTheEpoch() {
    let host = Host(intervals: 1)
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()
    XCTAssertEqual(client.join(interval, thread.name), 0)
    let epoch = client.begin(interval, start: 0, deadline: 2_000).first
    XCTAssertNotEqual(epoch, 0)

    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let reader = Running {
      host.space.pointee.reclaimer.domain.withRead(slot: 1) {
        entered.signal()
        leave.wait()
        return true
      }
    }
    entered.wait()

    client.close(interval)
    host.settle()
    XCTAssertEqual(host.intervals.pointee.intervalCount, 0)
    XCTAssertNil(host.withInterval(thread.koid, { _ in true }))
    XCTAssertEqual(host.departures, [thread.koid])
    XCTAssertEqual(host.intervals.pointee.activeCount, 0)

    // The slot does not return while a handle reader that could still hold
    // the header is inside the object epoch.
    XCTAssertEqual(client.create().status, status(33))
    leave.signal()
    XCTAssertEqual(reader.result(), true)
    var again = client.create()
    if again.status != 0 { again = client.create() }
    XCTAssertEqual(again.status, 0)
    XCTAssertEqual(host.destroyedElsewhere, 0)
  }

  func testThePoolAndTheHandleTableBoundCreation() {
    let host = Host(intervals: 2)
    var client = Client(host)
    XCTAssertEqual(client.create().status, 0)
    XCTAssertEqual(client.create().status, 0)
    XCTAssertEqual(client.create().status, status(33))

    var small = Client(host, handles: 1)
    let only = small.thread()
    XCTAssertNotEqual(only.name, 0)
    let before = host.intervals.pointee.intervalCount
    XCTAssertEqual(small.create().status, status(33))
    XCTAssertEqual(host.intervals.pointee.intervalCount, before)
  }

  func testCallWordCountsAreExact() {
    let host = Host()
    var client = Client(host)
    let interval = client.create().first
    let thread = client.thread()
    XCTAssertEqual(
      client.intervals.call(TarwinCall.workIntervalJoin, [interval]).status, status(1))
    XCTAssertEqual(
      client.intervals.call(TarwinCall.workIntervalBegin, [interval, 0]).status, status(1))
    XCTAssertEqual(
      client.intervals.call(TarwinCall.workIntervalComplete, [interval]).status, status(1))
    XCTAssertNil(client.intervals.argumentCount(for: TarwinCall.handleClose))
    XCTAssertEqual(client.intervals.call(TarwinCall.handleClose, [interval]).status, status(10))
    _ = thread
  }

  /// Work-interval registration consumes the recursive job memory ceiling
  /// before the object identity exists, and epoch reclamation reverses exactly
  /// that charge: one byte short refuses creation, the exact byte admits it,
  /// and after the interval dies another exact-size creation can reuse both
  /// the pool slot and its memory budget.
  func testWorkIntervalObjectMemoryConsumesTheJobMemoryCeilingExactly() {
    let registrationBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
        + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    let processFootprint = registrationBytes + UInt64(
      4 * MemoryLayout<ThreadSlot>.stride + 16 * MemoryLayout<HandleCell>.stride)
    let residentWithoutInterval = processFootprint + UInt64(MemoryLayout<JobMember>.stride)
    let intervalBytes = UInt64(
      MemoryLayout<WorkIntervalRecord>.stride + MemoryLayout<ObjectHeader>.stride
        + 8 * MemoryLayout<UInt64>.stride)

    var narrow = Host.wide
    narrow.footprint = residentWithoutInterval + intervalBytes - 1
    let refusedHost = Host(membersPerInterval: 8, rootLimits: narrow)
    var refusedClient = Client(refusedHost, handles: 16)
    XCTAssertEqual(refusedClient.create().status, status(30))

    var exact = Host.wide
    exact.footprint = residentWithoutInterval + intervalBytes
    let exactHost = Host(membersPerInterval: 8, rootLimits: exact)
    var exactClient = Client(exactHost, handles: 16)
    let created = exactClient.create()
    XCTAssertEqual(created.status, 0)
    exactClient.close(created.first)

    var again = exactClient.create()
    for _ in 0..<4 where again.status != 0 {
      exactHost.settle()
      again = exactClient.create()
    }
    XCTAssertEqual(again.status, 0)
    XCTAssertEqual(exactHost.destroyedElsewhere, 0)
  }
}
