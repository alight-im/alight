import TarwinObject
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private enum ControlSchedulerEvent: Equatable {
  case qos(thread: UInt64, old: UInt8, replacement: UInt8)
  case scheduling(thread: UInt64, priority: Int, slice: UInt64)
  case realtime(thread: UInt64, reservation: UInt64)
  case revoke(thread: UInt64, reservation: UInt64)
}

private struct ControlScheduler: LifecycleThreadControlScheduler {
  var events: [ControlSchedulerEvent] = []
  var nextQoS: LifecycleThreadSchedulerControlMutation = .committed
  var nextScheduling: LifecycleThreadSchedulerControlMutation = .committed
  var nextRealtime: LifecycleThreadSchedulerControlMutation = .committed
  var nextRevocation: LifecycleThreadSchedulerControlMutation = .committed

  mutating func replaceQoS(
    token: ThreadExecutionToken,
    old: UInt8,
    replacement: UInt8
  ) -> LifecycleThreadSchedulerControlMutation {
    events.append(.qos(thread: token.id, old: old, replacement: replacement))
    return nextQoS
  }

  mutating func replaceScheduling(
    token: ThreadExecutionToken,
    old: ThreadSchedulingContract,
    replacement: ThreadSchedulingContract
  ) -> LifecycleThreadSchedulerControlMutation {
    events.append(.scheduling(
      thread: token.id,
      priority: replacement.relativePriority,
      slice: replacement.requestedSlice))
    return nextScheduling
  }

  mutating func replaceRealtime(
    token: ThreadExecutionToken,
    contract: ThreadRealtimeContract
  ) -> LifecycleThreadSchedulerControlMutation {
    events.append(.realtime(thread: token.id, reservation: contract.reservationPpb))
    return nextRealtime
  }

  mutating func revokeRealtime(
    token: ThreadExecutionToken,
    contract: ThreadRealtimeContract
  ) -> LifecycleThreadSchedulerControlMutation {
    events.append(.revoke(thread: token.id, reservation: contract.reservationPpb))
    return nextRevocation
  }
}

final class LifecycleThreadControlApplicationTests: XCTestCase {
  private func admitMainThreadAssociation(
    _ fixture: BackingStoreFixture,
    lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    storage: UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> UInt32? {
    guard case .admitted(let owner) = storage.pointee.admitProcess(
      objectKoid: fixture.processKoid, lifecycle: lifecycle)
    else {
      XCTFail("process backing admission refused", file: file, line: line)
      return nil
    }
    guard storage.pointee.admitThread(
      objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid) == .admitted
    else {
      XCTFail("thread association admission refused", file: file, line: line)
      return nil
    }
    return owner
  }

  func testQoSApplicationCommitsExactSchedulerMutationAndRollsBackAdmissionRefusal() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()

      let realtimeWithoutEntitlement = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 5,
        scheduler: &scheduler)
      XCTAssertEqual(realtimeWithoutEntitlement, .notEntitled)
      XCTAssertEqual(realtimeWithoutEntitlement.threadApplyResult, .notEntitled)
      XCTAssertEqual(scheduler.events, [])

      let committed = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 4,
        scheduler: &scheduler)
      XCTAssertEqual(committed, .applied)
      XCTAssertEqual(committed.threadApplyResult, .ok)
      XCTAssertEqual(scheduler.events, [
        .qos(thread: fixture.threadKoid, old: 2, replacement: 4)
      ])
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 4)

      scheduler.nextQoS = .admissionRefused
      let refused = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 1,
        scheduler: &scheduler)
      XCTAssertEqual(refused, .denied)
      XCTAssertEqual(refused.threadApplyResult, .denied)
      XCTAssertEqual(scheduler.events.count, 2)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 4)
    }
  }

  func testRealtimeQoSClassRequiresReservationAndReaffirmsExactly() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore(entitlements: TarwinEntitlement.schedulingRealtime) {
      lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()

      let unreserved = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 5,
        scheduler: &scheduler)
      XCTAssertEqual(unreserved, .unsupported)
      XCTAssertEqual(unreserved.threadApplyResult, .unsupported)
      XCTAssertEqual(scheduler.events, [])
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 2)

      let installed = LifecycleThreadControlApplication.applyRealtime(
        backing: backing,
        object: fixture.threadObject,
        replacing: 0,
        period: 10_000_000,
        computation: 2_000_000,
        constraint: 5_000_000,
        scheduler: &scheduler)
      XCTAssertEqual(installed, .applied)
      scheduler.events.removeAll()

      let ordinaryWhileReserved = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 4,
        scheduler: &scheduler)
      XCTAssertEqual(ordinaryWhileReserved, .unsupported)
      XCTAssertEqual(ordinaryWhileReserved.threadApplyResult, .unsupported)
      XCTAssertEqual(scheduler.events, [])
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 5)

      let reaffirmed = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 5,
        scheduler: &scheduler)
      XCTAssertEqual(reaffirmed, .applied)
      XCTAssertEqual(scheduler.events, [
        .qos(thread: fixture.threadKoid, old: 5, replacement: 5)
      ])
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 5)
    }
  }

  func testSchedulingApplicationValidatesBeforeSchedulerAndCommitsExactContract() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()

      let invalid = LifecycleThreadControlApplication.applyScheduling(
        backing: backing,
        object: fixture.threadObject,
        relativePriority: 16,
        requestedSlice: 3_000_000,
        scheduler: &scheduler)
      XCTAssertEqual(invalid, .denied)
      XCTAssertEqual(scheduler.events, [])

      let committed = LifecycleThreadControlApplication.applyScheduling(
        backing: backing,
        object: fixture.threadObject,
        relativePriority: 7,
        requestedSlice: 9_000_000,
        scheduler: &scheduler)
      XCTAssertEqual(committed, .applied)
      XCTAssertEqual(scheduler.events, [
        .scheduling(thread: fixture.threadKoid, priority: 7, slice: 9_000_000)
      ])
      XCTAssertEqual(
        lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.scheduling.relativePriority,
        7)
      XCTAssertEqual(
        lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.scheduling.requestedSlice,
        9_000_000)
    }
  }

  func testRealtimeApplicationDerivesMissingEntitlementBeforeSchedulerMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()

      let outcome = LifecycleThreadControlApplication.applyRealtime(
        backing: backing,
        object: fixture.threadObject,
        replacing: 0,
        period: 10_000_000,
        computation: 2_000_000,
        constraint: 5_000_000,
        scheduler: &scheduler)
      XCTAssertEqual(outcome, .notEntitled)
      XCTAssertEqual(outcome.threadApplyResult, .notEntitled)
      XCTAssertEqual(scheduler.events, [])
      XCTAssertEqual(jobs.pointee.realtimeUsedPpb(for: lifecycle.pointee.job), 0)
    }
  }

  func testRealtimeApplicationPreservesEntitlementAdmissionAndRevocationEvidence() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore(entitlements: TarwinEntitlement.schedulingRealtime) {
      lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()

      let installed = LifecycleThreadControlApplication.applyRealtime(
        backing: backing,
        object: fixture.threadObject,
        replacing: 0,
        period: 10_000_000,
        computation: 2_000_000,
        constraint: 5_000_000,
        scheduler: &scheduler)
      XCTAssertEqual(installed, .applied)
      guard case .realtime(let realtimeThread, let reservation) = scheduler.events.first else {
        XCTFail("realtime installation did not reach the scheduler leaf")
        return
      }
      XCTAssertEqual(realtimeThread, fixture.threadKoid)
      XCTAssertEqual(jobs.pointee.realtimeUsedPpb(for: lifecycle.pointee.job), reservation)

      scheduler.nextRevocation = .inconsistentSchedulerState
      let refusedRevocation = LifecycleThreadControlApplication.applyRealtimeRevocation(
        backing: backing,
        object: fixture.threadObject,
        scheduler: &scheduler)
      XCTAssertEqual(refusedRevocation, .inconsistentMachineState)
      XCTAssertEqual(refusedRevocation.threadApplyResult, .unsupported)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.realtime?.reservationPpb, reservation)
      XCTAssertEqual(jobs.pointee.realtimeUsedPpb(for: lifecycle.pointee.job), reservation)

      scheduler.nextRevocation = .committed
      let revoked = LifecycleThreadControlApplication.applyRealtimeRevocation(
        backing: backing,
        object: fixture.threadObject,
        scheduler: &scheduler)
      XCTAssertEqual(revoked, .applied)
      XCTAssertEqual(scheduler.events.last, .revoke(thread: fixture.threadKoid, reservation: reservation))
      XCTAssertNil(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.realtime)
      XCTAssertEqual(jobs.pointee.realtimeUsedPpb(for: lifecycle.pointee.job), 0)
    }
  }

  func testSchedulerUnknownThreadAfterExactValidationIsMachineInconsistency() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()
      scheduler.nextQoS = .unknownThread

      let outcome = LifecycleThreadControlApplication.applyQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 3,
        scheduler: &scheduler)
      XCTAssertEqual(outcome, .inconsistentMachineState)
      XCTAssertEqual(outcome.threadApplyResult, .unsupported)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 2)
    }
  }

  func testRepeatedApplicationsStayIndexedAcrossControlPopulation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var scheduler = ControlScheduler()
      var failures = 0
      measureKernelOperations {
        for index in 0..<256 {
          let outcome = LifecycleThreadControlApplication.applyQoS(
            backing: backing,
            object: fixture.threadObject,
            qos: UInt8(index % 5),
            scheduler: &scheduler)
          if outcome != .applied { failures += 1 }
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(scheduler.events.count, 2_560)
      XCTAssertEqual(scheduler.events.last, .qos(thread: fixture.threadKoid, old: 4, replacement: 0))
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 0)
    }
  }
}
