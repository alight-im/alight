import TarwinDeviceKit
import XCTest

final class DeviceKitAdvancedErrorTests: XCTestCase {
  private func sample(
    correctableStatus: UInt32 = 0,
    correctableMask: UInt32 = 0,
    uncorrectableStatus: UInt32 = 0,
    uncorrectableMask: UInt32 = 0,
    uncorrectableSeverity: UInt32 = 0
  ) -> PciAdvancedErrorSample {
    guard let sample = PciAdvancedErrorSample(
      correctableStatus: correctableStatus, correctableMask: correctableMask,
      uncorrectableStatus: uncorrectableStatus, uncorrectableMask: uncorrectableMask,
      uncorrectableSeverity: uncorrectableSeverity)
    else {
      XCTFail("sample rejected")
      fatalError()
    }
    return sample
  }

  func testReservedBitsRejectWholeSample() {
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 1 << 1, correctableMask: 0,
        uncorrectableStatus: 0, uncorrectableMask: 0, uncorrectableSeverity: 0))
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 1 << 2,
        uncorrectableStatus: 0, uncorrectableMask: 0, uncorrectableSeverity: 0))
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: 1, uncorrectableMask: 0, uncorrectableSeverity: 0))
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: 0, uncorrectableMask: 1 << 11, uncorrectableSeverity: 0))
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: 0, uncorrectableMask: 0, uncorrectableSeverity: 1 << 3))
  }

  func testNoUnmaskedErrorHasNoAction() {
    XCTAssertTrue(pciAdvancedErrorActions(sample: sample()).isEmpty)
    XCTAssertTrue(
      pciAdvancedErrorActions(
        sample: sample(
          correctableStatus: PciCorrectableErrors.badTlp.rawValue,
          correctableMask: PciCorrectableErrors.badTlp.rawValue,
          uncorrectableStatus: PciUncorrectableErrors.completionTimeout.rawValue,
          uncorrectableMask: PciUncorrectableErrors.completionTimeout.rawValue))
        .isEmpty)
  }

  func testCorrectableOnlyIsDeliveredWithoutRecovery() {
    let actions = pciAdvancedErrorActions(
      sample: sample(correctableStatus: PciCorrectableErrors.replayTimerTimeout.rawValue))
    guard actions.count == 1, case .deliverEvent(let event) = actions[0] else {
      return XCTFail("expected delivery only: \(actions)")
    }
    XCTAssertEqual(event.correctable, .replayTimerTimeout)
    XCTAssertTrue(event.nonfatalUncorrectable.isEmpty)
    XCTAssertTrue(event.fatalUncorrectable.isEmpty)
  }

  func testNonfatalUncorrectableRequestsRecoveryAfterDelivery() {
    let bit = PciUncorrectableErrors.unsupportedRequest.rawValue
    let actions = pciAdvancedErrorActions(
      sample: sample(uncorrectableStatus: bit, uncorrectableSeverity: 0))
    XCTAssertEqual(actions.count, 2)
    guard case .deliverEvent(let event) = actions[0] else {
      return XCTFail("event must precede recovery")
    }
    XCTAssertEqual(actions[1], .requestDriverRecovery)
    XCTAssertEqual(event.nonfatalUncorrectable, .unsupportedRequest)
    XCTAssertTrue(event.fatalUncorrectable.isEmpty)
  }

  func testFatalUncorrectableRestartsAndSubsumesNonfatalRecovery() {
    let fatalBit = PciUncorrectableErrors.dataLinkProtocol.rawValue
    let nonfatalBit = PciUncorrectableErrors.completionTimeout.rawValue
    let correctableBit = PciCorrectableErrors.correctedInternal.rawValue
    let actions = pciAdvancedErrorActions(
      sample: sample(
        correctableStatus: correctableBit,
        uncorrectableStatus: fatalBit | nonfatalBit,
        uncorrectableSeverity: fatalBit))
    XCTAssertEqual(actions.count, 2)
    guard case .deliverEvent(let event) = actions[0] else {
      return XCTFail("event must precede restart")
    }
    XCTAssertEqual(actions[1], .restartDriver)
    XCTAssertEqual(event.correctable, .correctedInternal)
    XCTAssertEqual(event.nonfatalUncorrectable, .completionTimeout)
    XCTAssertEqual(event.fatalUncorrectable, .dataLinkProtocol)
  }

  func testEveryDefinedBitIsAcceptedExactly() {
    XCTAssertEqual(PciCorrectableErrors.validBits, 0x0000_f1c1)
    XCTAssertEqual(PciUncorrectableErrors.validBits, 0xffff_f030)
    XCTAssertNotNil(
      PciAdvancedErrorSample(
        correctableStatus: PciCorrectableErrors.validBits,
        correctableMask: PciCorrectableErrors.validBits,
        uncorrectableStatus: PciUncorrectableErrors.validBits,
        uncorrectableMask: PciUncorrectableErrors.validBits,
        uncorrectableSeverity: PciUncorrectableErrors.validBits))
  }
}
