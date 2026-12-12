import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class PresenceSubmissionWireTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x2000
  private let rw: UInt64 = (1 << 2) | (1 << 3)

  private func optionsRecord(
    rights: UInt64 = 1, lifetime: UInt64 = 0, flags: UInt64 = 0,
    forProcess: UInt64 = 0, startLocation: UInt64 = 0
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 96)
    func put(_ value: UInt64, at word: Int) {
      for index in 0..<8 {
        bytes[word * 8 + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
      }
    }
    put(rights, at: 0)
    put((flags << 32) | lifetime, at: 1)
    put(forProcess, at: 2)
    put(startLocation, at: 3)
    return bytes
  }

  private func optionsBytes<R>(
    _ record: [UInt8]?, _ body: (UnsafeRawBufferPointer?) -> R
  ) -> R {
    guard let record else { return body(nil) }
    return record.withUnsafeBytes { body($0) }
  }

  func testGrantRequestMalformedWirePrecedesEveryCapabilityEdge() {
    var admission = PresenceAdmissionEvidence()
    admission.presence = .invalidHandle
    let plan = evaluateGrantRequestSubmissionWire(
      rights: 0, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: admission, publication: PresencePublicationEvidence())
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.validateWireShape])
    XCTAssertEqual(plan.copyEdge, .none)
  }

  func testGrantRequestAdmissionAndPublicationOrder() {
    let plan = evaluateGrantRequestSubmissionWire(
      rights: rw, lifetime: 2, forProcess: 5, tokenAddress: 0x1000,
      userRange: userRange, admission: PresenceAdmissionEvidence(),
      publication: PresencePublicationEvidence(
        target: .granted(rights: rw), brokered: .managed))
    XCTAssertEqual(plan.outcome, .submitted)
    XCTAssertEqual(
      plan.steps,
      [
        .validateWireShape,
        .provePresence,
        .proveCompletionPort,
        .proveTargetNode,
        .proveCompletionPort,
        .proveBrokeredProcess,
        .reproveCompletionPort,
        .reprovePresence,
        .reproveTargetNode,
        .compareWideningRights,
        .reproveBrokeredProcess,
        .copyInteractionToken,
        .forwardToPresenceService,
      ])
    XCTAssertEqual(plan.copyEdge, .interactionToken)
  }

  func testGrantRequestTargetPreflightRechecksTheCompletionPort() {
    var admission = PresenceAdmissionEvidence()
    admission.portAfterTarget = .invalidHandle
    let plan = evaluateGrantRequestSubmissionWire(
      rights: rw, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: admission, publication: PresencePublicationEvidence())
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [.validateWireShape, .provePresence, .proveCompletionPort, .proveTargetNode, .proveCompletionPort])
  }

  func testGrantRequestZeroForProcessSkipsBothBrokeredLookups() {
    let plan = evaluateGrantRequestSubmissionWire(
      rights: 1, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: PresenceAdmissionEvidence(),
      publication: PresencePublicationEvidence(target: .granted(rights: 1)))
    XCTAssertEqual(plan.outcome, .submitted)
    XCTAssertFalse(plan.steps.contains(.proveBrokeredProcess))
    XCTAssertFalse(plan.steps.contains(.reproveBrokeredProcess))
  }

  func testGrantRequestPublicationTargetRightsAreCurrentWideningEvidence() {
    let plan = evaluateGrantRequestSubmissionWire(
      rights: 1 << 2, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: PresenceAdmissionEvidence(),
      publication: PresencePublicationEvidence(target: .granted(rights: rw)))
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps.last, .compareWideningRights)
    XCTAssertEqual(plan.copyEdge, .none)
  }

  func testGrantRequestPublicationHandleReplacementBeatsTokenCopyEvidence() {
    var publication = PresencePublicationEvidence(target: .granted(rights: rw))
    publication.presence = .invalidHandle
    publication.tokenCopySucceeds = false
    let plan = evaluateGrantRequestSubmissionWire(
      rights: rw, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: PresenceAdmissionEvidence(), publication: publication)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.steps.last, .reprovePresence)
    XCTAssertEqual(plan.copyEdge, .none)
  }

  func testGrantRequestTokenFaultFollowsAllCapabilityEvidence() {
    var publication = PresencePublicationEvidence(target: .granted(rights: rw))
    publication.tokenCopySucceeds = false
    let plan = evaluateGrantRequestSubmissionWire(
      rights: rw, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: PresenceAdmissionEvidence(), publication: publication)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps.last, .copyInteractionToken)
    XCTAssertEqual(plan.copyEdge, .interactionToken)
  }

  func testPickerOptionContentsAreValidatedOnlyAfterCapabilityRepublication() {
    let valid = optionsRecord(rights: rw, lifetime: 1, forProcess: 5, startLocation: 9)
    optionsBytes(valid) { copied in
      let plan = evaluatePickerPresentSubmissionWire(
        mode: 4, optionsAddress: 0x1000, tokenAddress: 0x1100,
        pickerOptionsCopied: copied, userRange: userRange,
        admission: PresenceAdmissionEvidence(),
        publication: PresencePublicationEvidence())
      XCTAssertEqual(plan.outcome, .submitted)
      XCTAssertEqual(
        plan.steps,
        [
          .validateWireShape,
          .provePresence,
          .proveCompletionPort,
          .reproveCompletionPort,
          .reprovePresence,
          .copyPickerOptions,
          .validatePickerOptions,
          .provePickerStartNode,
          .reproveBrokeredProcess,
          .copyInteractionToken,
          .forwardToPresenceService,
        ])
      XCTAssertEqual(plan.copyEdge, .pickerOptionsThenInteractionToken)
    }
  }

  func testPickerCopiedRecordFaultPrecedesStartAndBrokeredEvidence() {
    var publication = PresencePublicationEvidence()
    publication.pickerStart = .invalidHandle
    let invalid = optionsRecord(rights: 0)
    optionsBytes(invalid) { copied in
      let plan = evaluatePickerPresentSubmissionWire(
        mode: 0, optionsAddress: 0x1000, tokenAddress: 0x1100,
        pickerOptionsCopied: copied, userRange: userRange,
        admission: PresenceAdmissionEvidence(), publication: publication)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps.last, .validatePickerOptions)
      XCTAssertFalse(plan.steps.contains(.provePickerStartNode))
      XCTAssertFalse(plan.steps.contains(.reproveBrokeredProcess))
    }
  }

  func testNonMainProcessIsRefusedBeforePresenceHandleEvidence() {
    var admission = PresenceAdmissionEvidence(callerIsMainProcess: false)
    admission.presence = .invalidHandle
    let plan = evaluateGrantRestoreSubmissionWire(
      admission: admission, publication: PresencePublicationEvidence())
    XCTAssertEqual(plan.outcome, .refused(.notMainProcess))
    XCTAssertEqual(plan.steps, [.validateWireShape, .provePresence])
  }

  func testPickerCopyEdgeStopsAtTheLastAttemptedRecord() {
    let invalid = optionsRecord(rights: 0)
    optionsBytes(invalid) { copied in
      let invalidOptions = evaluatePickerPresentSubmissionWire(
        mode: 0, optionsAddress: 0x1000, tokenAddress: 0x1100,
        pickerOptionsCopied: copied, userRange: userRange,
        admission: PresenceAdmissionEvidence(), publication: PresencePublicationEvidence())
      XCTAssertEqual(invalidOptions.copyEdge, .pickerOptions)
    }

    let valid = optionsRecord(rights: rw)
    optionsBytes(valid) { copied in
      var publication = PresencePublicationEvidence()
      publication.tokenCopySucceeds = false
      let tokenFault = evaluatePickerPresentSubmissionWire(
        mode: 0, optionsAddress: 0x1000, tokenAddress: 0x1100,
        pickerOptionsCopied: copied, userRange: userRange,
        admission: PresenceAdmissionEvidence(), publication: publication)
      XCTAssertEqual(tokenFault.outcome, .refused(.invalidArgument))
      XCTAssertEqual(tokenFault.copyEdge, .pickerOptionsThenInteractionToken)
    }
  }

  func testPickerZeroOptionalHandlesSkipTheirEvidence() {
    let valid = optionsRecord(rights: rw)
    optionsBytes(valid) { copied in
      let plan = evaluatePickerPresentSubmissionWire(
        mode: 0, optionsAddress: 0x1000, tokenAddress: 0x1100,
        pickerOptionsCopied: copied, userRange: userRange,
        admission: PresenceAdmissionEvidence(), publication: PresencePublicationEvidence())
      XCTAssertEqual(plan.outcome, .submitted)
      XCTAssertFalse(plan.steps.contains(.provePickerStartNode))
      XCTAssertFalse(plan.steps.contains(.reproveBrokeredProcess))
    }
  }

  func testAuthorizationBrokeredEvidenceIsAdmissionThenPublication() {
    let plan = evaluateAuthorizationRequestSubmissionWire(
      capabilityAddress: 0x1000, capabilityCount: 12,
      parametersAddress: 0x1100, parametersCount: 8,
      forProcess: 5, tokenAddress: 0x1200, userRange: userRange,
      admission: PresenceAdmissionEvidence(), publication: PresencePublicationEvidence())
    XCTAssertEqual(plan.outcome, .submitted)
    XCTAssertEqual(
      plan.steps,
      [
        .validateWireShape,
        .provePresence,
        .proveCompletionPort,
        .proveBrokeredProcess,
        .reproveCompletionPort,
        .reprovePresence,
        .reproveBrokeredProcess,
        .copyInteractionToken,
        .forwardToPresenceService,
      ])
  }

  func testGrantListOutputShapePrecedesInspectEvidence() {
    var admission = PresenceAdmissionEvidence()
    admission.presence = .accessDenied
    let malformed = evaluateGrantListSubmissionWire(
      outputAddress: 0x1ff0, outputCount: 0x20, userRange: userRange,
      admission: admission, publication: PresencePublicationEvidence())
    XCTAssertEqual(malformed.outcome, .refused(.invalidArgument))
    XCTAssertEqual(malformed.steps, [.validateWireShape])

    let denied = evaluateGrantListSubmissionWire(
      outputAddress: 0x1000, outputCount: 0x20, userRange: userRange,
      admission: admission, publication: PresencePublicationEvidence())
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))
    XCTAssertEqual(denied.steps, [.validateWireShape, .provePresence])
  }

  func testGrantReleaseAndInfoHaveNoPresenceEvidence() {
    let release = evaluateGrantReleaseSubmissionWire(
      admission: PresenceAdmissionEvidence(), publication: PresencePublicationEvidence())
    XCTAssertEqual(release.outcome, .submitted)
    XCTAssertFalse(release.steps.contains(.provePresence))
    XCTAssertFalse(release.steps.contains(.reprovePresence))

    let info = evaluateGrantInfoSubmissionWire(
      outputAddress: 0x1000, outputCount: 128, userRange: userRange,
      admission: PresenceAdmissionEvidence(), publication: PresencePublicationEvidence())
    XCTAssertEqual(info.outcome, .submitted)
    XCTAssertFalse(info.steps.contains(.provePresence))
    XCTAssertFalse(info.steps.contains(.reprovePresence))
  }

  func testServiceOutcomeIsReachedOnlyAfterEveryInputEdge() {
    var publication = PresencePublicationEvidence(target: .granted(rights: rw))
    publication.service = .notFound
    let plan = evaluateGrantRequestSubmissionWire(
      rights: rw, lifetime: 0, forProcess: 0, tokenAddress: 0x1000,
      userRange: userRange, admission: PresenceAdmissionEvidence(), publication: publication)
    XCTAssertEqual(plan.outcome, .refused(.notFound))
    XCTAssertEqual(plan.steps.last, .forwardToPresenceService)
    XCTAssertEqual(plan.copyEdge, .interactionToken)
  }
}
