import TarwinSyscallEdge
import XCTest

final class WorkIntervalEdgeTests: XCTestCase {
  func testCreateSettlesAndReclaimsBeforeChargingMemoryAndInstalling() {
    let plan = assessWorkIntervalCreateEdge(
      creation: .objectCreated, installation: .installed(name: 44))

    XCTAssertEqual(plan.outcome, .created(name: 44))
    XCTAssertEqual(
      plan.steps,
      [
        .settleDestroyedIntervals, .reclaimRetiredSlots, .takeFreeObjectSlot,
        .chargeFixedRegistrationMemory, .issueObjectIdentity, .constructSchedulerGroup,
        .installHandle, .releaseConstructionReference,
      ])
  }

  func testCreateMemoryRefusalIsDistinctFromCapacityAndIdentityFailure() {
    XCTAssertEqual(
      assessWorkIntervalCreateEdge(creation: .noFreeSlot, installation: .failed).outcome,
      .refused(.tooManyHandles))
    XCTAssertEqual(
      assessWorkIntervalCreateEdge(creation: .memoryRefused, installation: .failed).outcome,
      .refused(.outOfMemory))

    let identity = assessWorkIntervalCreateEdge(
      creation: .objectIdentityUnavailable, installation: .failed)
    XCTAssertEqual(identity.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      identity.steps,
      [
        .settleDestroyedIntervals, .reclaimRetiredSlots, .takeFreeObjectSlot,
        .chargeFixedRegistrationMemory, .issueObjectIdentity,
        .reverseFixedRegistrationMemory,
      ])
  }

  func testCreateInstallationFailureReleasesAndSettlesTheFreshObject() {
    let plan = assessWorkIntervalCreateEdge(creation: .objectCreated, installation: .failed)

    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      Array(plan.steps.suffix(2)),
      [.releaseConstructionReference, .settleFailedConstruction])
    XCTAssertTrue(plan.steps.contains(.installHandle))
  }

  func testJoinProvesIntervalBeforeThreadAndRefusesPreflightInArgumentOrder() {
    let missingInterval = assessWorkIntervalJoinEdge(
      intervalPreflight: .missing, thread: .missing,
      intervalAdmission: .missing, spaceObject: .foreignHeader,
      schedulerThread: .notScheduled, groupCapacity: .full)
    XCTAssertEqual(missingInterval.outcome, .refused(.invalidHandle))
    XCTAssertEqual(missingInterval.steps, [.preflightIntervalHandle])

    let wrongThread = assessWorkIntervalJoinEdge(
      intervalPreflight: .present, thread: .wrongType,
      intervalAdmission: .missing, spaceObject: .foreignHeader,
      schedulerThread: .notScheduled, groupCapacity: .full)
    XCTAssertEqual(wrongThread.outcome, .refused(.wrongType))
    XCTAssertEqual(wrongThread.steps, [.preflightIntervalHandle, .resolveThreadHandle])
  }

  func testJoinAdmissionRaceAndForeignHeaderAreSynchronousRefusals() {
    let closed = assessWorkIntervalJoinEdge(
      intervalPreflight: .present, thread: .present(koid: 77),
      intervalAdmission: .missing, spaceObject: .owned,
      schedulerThread: .available, groupCapacity: .available)
    XCTAssertEqual(closed.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      closed.steps,
      [
        .preflightIntervalHandle, .resolveThreadHandle, .settleDestroyedIntervals,
        .resolveIntervalHandleAtObjectBoundary,
      ])

    let foreign = assessWorkIntervalJoinEdge(
      intervalPreflight: .present, thread: .present(koid: 77),
      intervalAdmission: .present, spaceObject: .foreignHeader,
      schedulerThread: .available, groupCapacity: .available)
    XCTAssertEqual(foreign.outcome, .refused(.wrongType))
    XCTAssertEqual(foreign.steps.last, .proveSpaceObjectOwnership)
  }

  func testJoinSchedulerStatePrecedesGroupCapacityAndSuccessPublishesOnce() {
    let alreadyMember = assessWorkIntervalJoinEdge(
      intervalPreflight: .present, thread: .present(koid: 77),
      intervalAdmission: .present, spaceObject: .owned,
      schedulerThread: .alreadyInAnInterval, groupCapacity: .full)
    XCTAssertEqual(alreadyMember.outcome, .refused(.badState))
    XCTAssertEqual(alreadyMember.steps.last, .inspectThreadSchedulerState)

    let full = assessWorkIntervalJoinEdge(
      intervalPreflight: .present, thread: .present(koid: 77),
      intervalAdmission: .present, spaceObject: .owned,
      schedulerThread: .available, groupCapacity: .full)
    XCTAssertEqual(full.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(full.steps.last, .inspectGroupMembershipCapacity)
    XCTAssertFalse(full.steps.contains(.mutateSortedMembership))

    let joined = assessWorkIntervalJoinEdge(
      intervalPreflight: .present, thread: .present(koid: 77),
      intervalAdmission: .present, spaceObject: .owned,
      schedulerThread: .available, groupCapacity: .available)
    XCTAssertEqual(joined.outcome, .joined(thread: 77))
    XCTAssertEqual(
      Array(joined.steps.suffix(3)),
      [.mutateSortedMembership, .publishMembershipBoostChange, .insertMembershipIndexEntry])
  }

  func testLeaveRequiresExactIntervalMembershipBeforeRemoval() {
    for membership in [WorkIntervalMembershipEvidence.notMember, .memberOfAnotherInterval] {
      let plan = assessWorkIntervalLeaveEdge(
        intervalPreflight: .present, thread: .present(koid: 77),
        intervalAdmission: .present, spaceObject: .owned,
        membership: membership)
      XCTAssertEqual(plan.outcome, .refused(.notFound))
      XCTAssertEqual(plan.steps.last, .lookupMembershipIndex)
    }

    let left = assessWorkIntervalLeaveEdge(
      intervalPreflight: .present, thread: .present(koid: 77),
      intervalAdmission: .present, spaceObject: .owned,
      membership: .memberOfThisInterval)
    XCTAssertEqual(left.outcome, .left(thread: 77))
    XCTAssertEqual(
      Array(left.steps.suffix(3)),
      [
        .mutateSortedMembership, .removeMembershipIndexEntry, .clearThreadBoost,
      ])
  }

  func testBeginActiveStatePrecedesEffectiveDeadlineEvidence() {
    let plan = assessWorkIntervalBeginEdge(
      start: 0, deadline: 1,
      resolution: .present, spaceObject: .owned,
      alreadyActive: true, schedulerNow: 100, completionFloor: 200,
      issuance: .generationExhausted)

    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps.last, .inspectActiveState)
  }

  func testBeginZeroStartUsesTheLaterClockOrCompletionFloor() {
    let floorWins = assessWorkIntervalBeginEdge(
      start: 0, deadline: 250,
      resolution: .present, spaceObject: .owned,
      alreadyActive: false, schedulerNow: 100, completionFloor: 200,
      issuance: .issued(epoch: 9))
    XCTAssertEqual(floorWins.outcome, .begun(epoch: 9, effectiveStart: 200))
    XCTAssertEqual(
      Array(floorWins.steps.suffix(3)),
      [.issueEpoch, .publishIntervalBoostChange, .activateInterval])

    let impossible = assessWorkIntervalBeginEdge(
      start: 0, deadline: 150,
      resolution: .present, spaceObject: .owned,
      alreadyActive: false, schedulerNow: 100, completionFloor: 200,
      issuance: .issued(epoch: 9))
    XCTAssertEqual(impossible.outcome, .refused(.invalidArgument))
    XCTAssertEqual(impossible.steps.last, .validateEffectiveDeadline)
  }

  func testBeginGenerationExhaustionDoesNotActivateAnInterval() {
    let plan = assessWorkIntervalBeginEdge(
      start: 20, deadline: 30,
      resolution: .present, spaceObject: .owned,
      alreadyActive: false, schedulerNow: 1, completionFloor: 0,
      issuance: .generationExhausted)

    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(plan.steps.last, .issueEpoch)
    XCTAssertFalse(plan.steps.contains(.activateInterval))
  }

  func testCompleteInactiveStatePrecedesEpochComparison() {
    let inactive = assessWorkIntervalCompleteEdge(
      epoch: 1,
      resolution: .present, spaceObject: .owned,
      activeEpoch: nil, effectiveStart: 10, schedulerNow: 20, completionFloor: 15)
    XCTAssertEqual(inactive.outcome, .refused(.badState))
    XCTAssertEqual(inactive.steps.last, .inspectActiveState)

    let stale = assessWorkIntervalCompleteEdge(
      epoch: 8,
      resolution: .present, spaceObject: .owned,
      activeEpoch: 9, effectiveStart: 10, schedulerNow: 20, completionFloor: 15)
    XCTAssertEqual(stale.outcome, .refused(.invalidArgument))
    XCTAssertEqual(stale.steps.last, .compareEpoch)
  }

  func testCompletePublishesAtTheLatestClockStartAndChargeFloor() {
    let plan = assessWorkIntervalCompleteEdge(
      epoch: 9,
      resolution: .present, spaceObject: .owned,
      activeEpoch: 9, effectiveStart: 30, schedulerNow: 20, completionFloor: 40)

    XCTAssertEqual(plan.outcome, .completed(at: 40))
    XCTAssertEqual(
      Array(plan.steps.suffix(4)),
      [
        .completeAtClampedTime, .publishIntervalBoostChange, .advanceCompletionFloor,
        .deactivateInterval,
      ])
  }
}
