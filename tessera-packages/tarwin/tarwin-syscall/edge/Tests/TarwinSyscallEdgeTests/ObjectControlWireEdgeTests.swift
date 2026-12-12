import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ObjectControlWireEdgeTests: XCTestCase {

  // MARK: - Object.signal

  private func signalPlan(
    setWord: UInt64 = 0,
    clearWord: UInt64 = 0,
    handle: ObjectSignalHandleEvidence = .present,
    kind: ObjectSignalKindEvidence = .event,
    signalRightHeld: Bool = true,
    endpoint: ObjectSignalEndpointEvidence = .open,
    targetSignals: UInt32 = 0
  ) -> ObjectSignalWirePlan {
    assessObjectSignalWire(
      setWord: setWord, clearWord: clearWord, handle: handle, kind: kind,
      signalRightHeld: signalRightHeld, endpoint: endpoint, targetSignals: targetSignals)
  }

  func testObjectSignalMaskWordWidthPrecedesObjectEvidence() {
    for (set, clear) in [(UInt64(1) << 32, UInt64(0)), (0, UInt64(1) << 32)] {
      let plan = signalPlan(
        setWord: set, clearWord: clear, handle: .missing, kind: .otherKind,
        signalRightHeld: false)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateMaskWordWidth])
    }
  }

  func testObjectSignalMissingHandleIsInvalidHandle() {
    let plan = signalPlan(handle: .missing)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.steps, [.validateMaskWordWidth, .resolveHandle])
  }

  func testObjectSignalNonEventKindIsWrongTypeBeforeRights() {
    let plan = signalPlan(kind: .otherKind, signalRightHeld: false)
    XCTAssertEqual(plan.outcome, .refused(.wrongType))
    XCTAssertEqual(
      plan.steps, [.validateMaskWordWidth, .resolveHandle, .checkObjectKind])
  }

  func testObjectSignalMissingRightIsAccessDeniedBeforeVocabulary() {
    let plan = signalPlan(signalRightHeld: false, setWord: 1 << 16)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps,
      [.validateMaskWordWidth, .resolveHandle, .checkObjectKind, .checkSignalRight])
  }

  func testObjectSignalVocabularyExcludesReservedAndPeerClosedBits() {
    for bit in [UInt64(1) << 2, 1 << 5, 1 << 16, 1 << 23] {
      let plan = signalPlan(setWord: bit)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(
        plan.steps,
        [
          .validateMaskWordWidth, .resolveHandle, .checkObjectKind, .checkSignalRight,
          .validateMaskVocabulary,
        ])
    }
    // Signaled and every user bit are valid vocabulary.
    for bit in [UInt64(1) << 3, 1 << 24, 1 << 31] {
      let plan = signalPlan(setWord: bit)
      guard case .signaled = plan.outcome else {
        return XCTFail("bit \(bit) must be manually signalable")
      }
    }
  }

  func testObjectSignalOverlapIsNotMalformedAndClearThenSetOrdering() {
    // Overlapping bits end set because the update is (old & ~clear) | set.
    let plan = signalPlan(setWord: 1 << 24, clearWord: 1 << 24, targetSignals: 0)
    XCTAssertEqual(plan.outcome, .signaled(published: 1 << 24, notified: true))
  }

  func testObjectSignalUpdateArithmeticAndNotifyOnlyOnChange() {
    let old: UInt32 = (1 << 24) | (1 << 3)
    let cleared = signalPlan(clearWord: 1 << 24, targetSignals: old)
    XCTAssertEqual(cleared.outcome, .signaled(published: 1 << 3, notified: true))

    let unchanged = signalPlan(setWord: 1 << 3, targetSignals: old)
    XCTAssertEqual(unchanged.outcome, .signaled(published: old, notified: false))
  }

  func testObjectSignalClosedNamedEndIsInvalidHandle() {
    let plan = signalPlan(endpoint: .namedEndClosed)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [
        .validateMaskWordWidth, .resolveHandle, .checkObjectKind, .checkSignalRight,
        .validateMaskVocabulary, .inspectEndpointState,
      ])
  }

  func testObjectSignalClosedPeerEndIsPeerClosed() {
    let plan = signalPlan(kind: .eventPair, endpoint: .peerEndClosed)
    XCTAssertEqual(plan.outcome, .refused(.peerClosed))
    XCTAssertEqual(plan.steps.last, .inspectEndpointState)
  }

  // MARK: - Event.create / EventPair.create

  func testEventCreateMaskRefusalPrecedesCapacityEvidence() {
    for word in [UInt64(1) << 32, 1 << 2, 1 << 16] {
      let plan = assessEventCreateWire(
        pair: false, initialWord: word, freeSlots: 0, secondInstallFails: false)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateInitialMask])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testEventPairCreateNeverCarriesNonzeroInitial() {
    let plan = assessEventCreateWire(
      pair: true, initialWord: 1 << 24, freeSlots: 8, secondInstallFails: false)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.validateInitialMask])
  }

  func testEventCreateCapacityIsExactPerEndpoint() {
    let single = assessEventCreateWire(
      pair: false, initialWord: 0, freeSlots: 0, secondInstallFails: false)
    XCTAssertEqual(single.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(single.steps, [.validateInitialMask, .measureTableCapacity])
    XCTAssertEqual(single.ownership, .noMutation)

    let pairOneSlot = assessEventCreateWire(
      pair: true, initialWord: 0, freeSlots: 1, secondInstallFails: false)
    XCTAssertEqual(pairOneSlot.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(pairOneSlot.ownership, .noMutation)

    let pairTwoSlots = assessEventCreateWire(
      pair: true, initialWord: 0, freeSlots: 2, secondInstallFails: false)
    XCTAssertEqual(pairTwoSlots.outcome, .created)
    XCTAssertEqual(pairTwoSlots.ownership, .publishedAtomically)
  }

  func testEventPairSecondInstallFailureRollsBackTotally() {
    let plan = assessEventCreateWire(
      pair: true, initialWord: 0, freeSlots: 2, secondInstallFails: true)
    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(plan.ownership, .rolledBackTotally)
    XCTAssertEqual(
      plan.steps, [.validateInitialMask, .measureTableCapacity, .publishEndpoints])
  }

  func testEventCreateInitialWithinManualMaskSucceeds() {
    let plan = assessEventCreateWire(
      pair: false, initialWord: (1 << 3) | (1 << 31), freeSlots: 1,
      secondInstallFails: false)
    XCTAssertEqual(plan.outcome, .created)
    XCTAssertEqual(
      plan.steps, [.validateInitialMask, .measureTableCapacity, .publishEndpoints])
    XCTAssertEqual(plan.ownership, .publishedAtomically)
  }

  // MARK: - Object.setName

  private func setNamePlan(
    count: UInt64 = 4,
    spanInUserRange: Bool = true,
    resolution: ObjectSignalHandleEvidence = .present,
    setPropertyRightHeld: Bool = true,
    utf8Valid: Bool = true
  ) -> ObjectSetNameWirePlan {
    assessObjectSetNameWire(
      count: count, spanInUserRange: spanInUserRange, resolution: resolution,
      setPropertyRightHeld: setPropertyRightHeld, utf8Valid: utf8Valid)
  }

  func testObjectSetNameCountCeilingIsNameTooLong() {
    let plan = setNamePlan(count: 65, spanInUserRange: false, resolution: .missing)
    XCTAssertEqual(plan.outcome, .refused(.nameTooLong))
    XCTAssertEqual(plan.steps, [.validateCountCeiling])
    let exact = setNamePlan(count: 64)
    XCTAssertEqual(exact.outcome, .named)
  }

  func testObjectSetNameSpanPrecedesCapabilityResolution() {
    let plan = setNamePlan(spanInUserRange: false, resolution: .missing)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.validateCountCeiling, .validateInputSpan])
  }

  func testObjectSetNameRightsResolveBeforeUserAccess() {
    let missing = setNamePlan(resolution: .missing, utf8Valid: false)
    XCTAssertEqual(missing.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      missing.steps,
      [.validateCountCeiling, .validateInputSpan, .resolveRightsBeforeUserAccess])

    let denied = setNamePlan(setPropertyRightHeld: false, utf8Valid: false)
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      denied.steps,
      [.validateCountCeiling, .validateInputSpan, .resolveRightsBeforeUserAccess])
  }

  func testObjectSetNameUtf8ValidationFollowsCapability() {
    let plan = setNamePlan(utf8Valid: false)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      plan.steps,
      [
        .validateCountCeiling, .validateInputSpan, .resolveRightsBeforeUserAccess,
        .validateUtf8Content,
      ])
  }

  func testObjectSetNameSuccessPublishesAfterEveryEdge() {
    let plan = setNamePlan(count: 0)
    XCTAssertEqual(plan.outcome, .named)
    XCTAssertEqual(
      plan.steps,
      [
        .validateCountCeiling, .validateInputSpan, .resolveRightsBeforeUserAccess,
        .validateUtf8Content, .publishName,
      ])
  }

  // MARK: - Object.info

  private func infoPlan(
    topicWord: UInt64 = 1,
    versionWord: UInt64 = 1,
    spanInUserRange: Bool = true,
    resolution: ObjectSignalHandleEvidence = .present,
    inspectRightHeld: Bool = true,
    topicBelongsToType: Bool = true,
    versionSupported: Bool = true,
    requiredSize: UInt64 = 64,
    bytesAvailable: UInt64 = 64
  ) -> ObjectInfoWirePlan {
    assessObjectInfoWire(
      topicWord: topicWord, versionWord: versionWord,
      spanInUserRange: spanInUserRange, resolution: resolution,
      inspectRightHeld: inspectRightHeld, topicBelongsToType: topicBelongsToType,
      versionSupported: versionSupported, requiredSize: requiredSize,
      bytesAvailable: bytesAvailable)
  }

  func testObjectInfoScalarWidthPrecedesEveryObjectEdge() {
    for (topic, version) in [(UInt64(1) << 32, UInt64(1)), (1, UInt64(1) << 32)] {
      let plan = infoPlan(
        topicWord: topic, versionWord: version, spanInUserRange: false,
        resolution: .missing)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateScalarWidths])
    }
  }

  func testObjectInfoOutputSpanPrecedesHandleResolution() {
    let plan = infoPlan(spanInUserRange: false, resolution: .missing)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.validateScalarWidths, .validateOutputSpan])
  }

  func testObjectInfoInspectCapabilityPrecedesTopicEvidence() {
    let missing = infoPlan(resolution: .missing, topicBelongsToType: false)
    XCTAssertEqual(missing.outcome, .refused(.invalidHandle))

    let denied = infoPlan(inspectRightHeld: false, topicBelongsToType: false)
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      denied.steps,
      [.validateScalarWidths, .validateOutputSpan, .resolveInspectCapability])
  }

  func testObjectInfoForeignTopicIsUnsupported() {
    let plan = infoPlan(topicBelongsToType: false)
    XCTAssertEqual(plan.outcome, .refused(.unsupported))
    XCTAssertEqual(
      plan.steps,
      [
        .validateScalarWidths, .validateOutputSpan, .resolveInspectCapability,
        .validateTopicBelongsToType,
      ])
  }

  func testObjectInfoVersionPrecedesCapacityMeasurement() {
    let plan = infoPlan(versionSupported: false, bytesAvailable: 0)
    XCTAssertEqual(plan.outcome, .refused(.unsupported))
    XCTAssertEqual(
      plan.steps,
      [
        .validateScalarWidths, .validateOutputSpan, .resolveInspectCapability,
        .validateTopicBelongsToType, .validateRecordVersion,
      ])
  }

  func testObjectInfoShortBufferIsExactRequiredSizeWithoutWrite() {
    let plan = infoPlan(requiredSize: 64, bytesAvailable: 63)
    XCTAssertEqual(plan.outcome, .bufferTooSmall(required: 64))
    XCTAssertEqual(
      plan.steps,
      [
        .validateScalarWidths, .validateOutputSpan, .resolveInspectCapability,
        .validateTopicBelongsToType, .validateRecordVersion, .measureBufferCapacity,
      ])
  }

  func testObjectInfoSuccessAnswersExactRecordSize() {
    let plan = infoPlan(requiredSize: 64, bytesAvailable: 4096)
    XCTAssertEqual(plan.outcome, .written(size: 64))
    XCTAssertEqual(plan.steps.last, .serializeSnapshot)
  }
}
