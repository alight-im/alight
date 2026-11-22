import TarwinGPU
import XCTest

private struct Drains: GpuRecoveryEvidence {
  var ready: Set<UInt8> = []
  var asked: [GpuRecoveryStage] = []
  mutating func complete(_ stage: GpuRecoveryStage) -> Bool {
    asked.append(stage)
    return ready.contains(stage.rawValue)
  }
  static var all: Drains { Drains(ready: [0, 1, 2, 3, 4]) }
}

private func recovery(
  members count: Int = 4, epoch: UInt64 = 77,
  _ body: (inout GpuDeviceRecovery) -> Void
) {
  let members = UnsafeMutableBufferPointer<GpuRecoveryMember>.allocate(capacity: count)
  members.initialize(repeating: GpuRecoveryMember())
  defer {
    members.deinitialize()
    members.deallocate()
  }
  guard
    let adapter = GpuAdapterFacts(
      adapter: 44, device: 55, slotEpoch: epoch,
      supportedOperations: GpuOperationClass.render, capabilities: 0, replacing: false),
    var value = GpuDeviceRecovery(adapter: adapter, members: members)
  else { return XCTFail("recovery setup rejected") }
  body(&value)
}

final class GpuDeviceRecoveryTests: XCTestCase {
  func testDeviceRecoveryRunsEveryStepInOrderBeforeANewEpoch() {
    recovery { r in
      XCTAssertTrue(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.enroll(context: 1, epoch: 77))
      XCTAssertFalse(r.enroll(context: 1, epoch: 77))
      XCTAssertFalse(r.enroll(context: 2, epoch: 76), "a stale epoch enrolled")
      XCTAssertTrue(r.acceptsWork(context: 0, epoch: 77))
      XCTAssertFalse(r.acceptsWork(context: 2, epoch: 77))
      XCTAssertFalse(r.rebind(newEpoch: 78), "an epoch was replaced without a recovery")

      XCTAssertTrue(r.begin(scope: .device, reconstructible: false))
      XCTAssertFalse(r.begin(scope: .device, reconstructible: false))
      XCTAssertFalse(r.acceptsWork(context: 0, epoch: 77))
      XCTAssertFalse(r.enroll(context: 2, epoch: 77), "a context was created during recovery")
      XCTAssertEqual(r.pendingIndications, 2)

      var drains = Drains(ready: [0, 1])
      XCTAssertEqual(r.advance(evidence: &drains), .drainGpu)
      XCTAssertEqual(drains.asked, [.quarantine, .failTimelines, .drainGpu])
      XCTAssertFalse(r.rebind(newEpoch: 78), "an epoch was bound before GPU use drained")
      drains.asked = []
      drains.ready = [2, 3]
      XCTAssertEqual(r.advance(evidence: &drains), .drainScanout)
      XCTAssertEqual(
        drains.asked, [.drainGpu, .drainCpu, .drainScanout],
        "a completed step was asked again or a step was skipped")
      drains.asked = []
      drains.ready = [4]
      XCTAssertEqual(r.advance(evidence: &drains), .indicate)
      XCTAssertFalse(r.rebind(newEpoch: 78), "an epoch was bound before clients were told")

      XCTAssertEqual(r.indicate(context: 0), .deviceLost)
      XCTAssertNil(r.indicate(context: 0), "one indication was delivered twice")
      XCTAssertNil(r.indicate(context: 3), "a context that never existed was indicated")
      XCTAssertEqual(r.advance(evidence: &drains), .indicate)
      XCTAssertEqual(r.indicate(context: 1), .deviceLost)
      XCTAssertEqual(r.advance(evidence: &drains), .rebind)
      XCTAssertEqual(drains.asked, [.drainScanout], "drain evidence was polled after completion")

      XCTAssertFalse(r.rebind(newEpoch: 77), "an epoch was reused")
      XCTAssertFalse(r.rebind(newEpoch: 12), "an older epoch was bound")
      XCTAssertTrue(r.rebind(newEpoch: 78))
      XCTAssertTrue(r.isLive)
      XCTAssertEqual(r.epoch, 78)
      XCTAssertFalse(r.acceptsWork(context: 0, epoch: 77), "old-epoch work was accepted")
      XCTAssertFalse(r.acceptsWork(context: 0, epoch: 78), "an old context survived its epoch")
      XCTAssertFalse(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.enroll(context: 0, epoch: 78))
      XCTAssertTrue(r.acceptsWork(context: 0, epoch: 78))
    }
  }

  func testContextRecoveryIsolatesOneContext() {
    recovery { r in
      XCTAssertTrue(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.enroll(context: 1, epoch: 77))
      XCTAssertFalse(r.begin(scope: .context, context: 3, reconstructible: true))
      XCTAssertTrue(r.begin(scope: .context, context: 1, reconstructible: false))
      XCTAssertTrue(r.acceptsWork(context: 0, epoch: 77), "an unaffected context was stopped")
      XCTAssertFalse(r.acceptsWork(context: 1, epoch: 77))
      XCTAssertNil(r.indicate(context: 0), "an unaffected context was told of a reset")
      XCTAssertTrue(r.enroll(context: 2, epoch: 77), "an isolated recovery blocked the device")
      var drains = Drains.all
      XCTAssertEqual(r.advance(evidence: &drains), .indicate)
      XCTAssertEqual(r.indicate(context: 1), .reset)
      XCTAssertEqual(r.advance(evidence: &drains), .rebind)
      XCTAssertFalse(r.rebind(newEpoch: 78), "a context recovery replaced the device epoch")
      XCTAssertTrue(r.rebind(newEpoch: 77))
      XCTAssertFalse(r.acceptsWork(context: 1, epoch: 77), "the replaced context kept running")
      XCTAssertTrue(r.acceptsWork(context: 0, epoch: 77))
      XCTAssertTrue(r.enroll(context: 1, epoch: 77))
      XCTAssertTrue(r.acceptsWork(context: 1, epoch: 77))
    }
  }

  func testEscalationOnlyWidensAndRestartsEveryStep() {
    recovery { r in
      XCTAssertTrue(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.enroll(context: 1, epoch: 77))
      XCTAssertFalse(r.escalate(to: .device, reconstructible: true))
      XCTAssertTrue(r.begin(scope: .context, context: 0, reconstructible: true))
      XCTAssertEqual(r.indicate(context: 0), .reset)
      var drains = Drains(ready: [0, 1, 2])
      XCTAssertEqual(r.advance(evidence: &drains), .drainCpu)
      XCTAssertFalse(r.escalate(to: .context, reconstructible: true))
      XCTAssertTrue(r.escalate(to: .engine, reconstructible: true))
      XCTAssertEqual(r.scope, .engine)
      XCTAssertFalse(r.escalate(to: .context, reconstructible: true), "a recovery narrowed")
      XCTAssertFalse(r.acceptsWork(context: 1, epoch: 77))
      XCTAssertEqual(r.pendingIndications, 2)
      drains.asked = []
      drains.ready = [0, 1, 2, 3, 4]
      XCTAssertEqual(r.advance(evidence: &drains), .indicate)
      XCTAssertEqual(
        drains.asked, [.quarantine, .failTimelines, .drainGpu, .drainCpu, .drainScanout],
        "the wider scope reused the narrower scope's drains")
      XCTAssertEqual(r.indicate(context: 0), .reset, "the wider reset was not indicated")
      XCTAssertTrue(r.escalate(to: .device, reconstructible: false))
      XCTAssertEqual(r.indicate(context: 0), .deviceLost)
      XCTAssertEqual(r.indicate(context: 1), .deviceLost)
      XCTAssertEqual(r.advance(evidence: &drains), .rebind)
      XCTAssertTrue(r.rebind(newEpoch: 90))
    }
  }

  func testWithdrawnContextOwesNoIndication() {
    recovery { r in
      XCTAssertTrue(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.enroll(context: 1, epoch: 77))
      XCTAssertTrue(r.begin(scope: .engine, reconstructible: true))
      var drains = Drains.all
      XCTAssertEqual(r.advance(evidence: &drains), .indicate)
      XCTAssertEqual(r.indicate(context: 0), .reset)
      XCTAssertTrue(r.withdraw(context: 0))
      XCTAssertEqual(r.pendingIndications, 1)
      XCTAssertTrue(r.withdraw(context: 1), "a process exit could not leave a recovery")
      XCTAssertFalse(r.withdraw(context: 1))
      XCTAssertEqual(r.advance(evidence: &drains), .rebind)
      XCTAssertTrue(r.rebind(newEpoch: 78))
    }
  }

  func testRemovalEndsInLossAndNeverRebinds() {
    recovery { r in
      XCTAssertTrue(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.begin(scope: .context, context: 0, reconstructible: true))
      r.removeDevice()
      XCTAssertEqual(r.scope, .device)
      var drains = Drains(ready: [0, 1, 2, 3])
      XCTAssertEqual(r.advance(evidence: &drains), .drainScanout)
      XCTAssertFalse(r.isLost, "loss was final before scanout drained")
      drains.ready = [4]
      XCTAssertEqual(r.advance(evidence: &drains), .indicate)
      XCTAssertEqual(r.indicate(context: 0), .deviceLost)
      XCTAssertEqual(r.advance(evidence: &drains), .rebind)
      XCTAssertTrue(r.isLost)
      XCTAssertFalse(r.rebind(newEpoch: 78), "a removed device was rebound")
      XCTAssertFalse(r.enroll(context: 1, epoch: 77))
      XCTAssertFalse(r.acceptsWork(context: 0, epoch: 77))
      XCTAssertFalse(r.begin(scope: .device, reconstructible: true))
      XCTAssertNil(r.advance(evidence: &drains))
    }
  }

  func testUnfailedTimelinesBlockTheNewEpoch() {
    // The failTimelines step stays incomplete until the driver published the
    // failure on every affected timeline; later steps do not run before it.
    struct TimelineDrain: GpuRecoveryEvidence {
      var failed = false
      mutating func complete(_ stage: GpuRecoveryStage) -> Bool {
        stage != .failTimelines || failed
      }
    }
    recovery { r in
      XCTAssertTrue(r.enroll(context: 0, epoch: 77))
      XCTAssertTrue(r.begin(scope: .device, reconstructible: true))
      var drain = TimelineDrain()
      XCTAssertEqual(r.advance(evidence: &drain), .failTimelines)
      XCTAssertEqual(r.indicate(context: 0), .reset)
      XCTAssertFalse(r.rebind(newEpoch: 78), "an epoch was bound with unfailed work")
      drain.failed = true
      XCTAssertEqual(r.advance(evidence: &drain), .rebind)
      XCTAssertTrue(r.rebind(newEpoch: 78))
    }
  }
}
