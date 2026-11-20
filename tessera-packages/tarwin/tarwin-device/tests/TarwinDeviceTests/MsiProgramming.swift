import TarwinDevice
import XCTest

private struct MsiTestPlatform: MsiConfigPlatform {
  var events: [String] = []
  var failures: [String: Int] = [:]

  private mutating func step(_ name: String) -> Bool {
    events.append(name)
    if (failures[name] ?? 0) > 0 {
      failures[name]! -= 1
      return false
    }
    return true
  }

  mutating func disableMsi(capability: MsiCapability) -> Bool { step("disable") }
  mutating func writeMessageAddress(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool { step("address") }
  mutating func writeMessageData(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool { step("data") }
  mutating func writeMultipleMessageCount(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool { step("count") }
  mutating func verifyMessage(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool { step("verify") }
  mutating func maskAllocatedVectors(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool { step("mask-all") }
  mutating func enableMsi(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool { step("enable") }
  mutating func unmaskVector(
    capability: MsiCapability, assignment: MsiVectorAssignment, vector: UInt16
  ) -> Bool { step("unmask-\(vector)") }
}

private func msiCapability(wide: Bool = true, masking: Bool = true) -> MsiCapability {
  MsiCapability(
    offset: 0x40, capableVectorCount: 8, uses64BitAddress: wide,
    perVectorMasking: masking,
    maskOffset: masking ? (wide ? 0x50 : 0x4c) : nil,
    pendingOffset: masking ? (wide ? 0x54 : 0x50) : nil)
}

private func msiAssignment(
  count: UInt16 = 4, address: UInt64 = 0x0123_4567_89ab_c000, data: UInt16 = 0x40
) -> MsiVectorAssignment {
  MsiVectorAssignment(count: count, messageAddress: address, messageData: data)!
}

final class MsiProgrammingTests: XCTestCase {
  func testAssignmentValidatesExactPowerOfTwoCountAndVectorDataBits() {
    let assignment = msiAssignment()
    XCTAssertEqual(assignment.multipleMessageExponent, 2)
    XCTAssertEqual(assignment.allocationMask, 0xf)
    XCTAssertEqual(msiAssignment(count: 32).allocationMask, UInt32.max)
    XCTAssertNil(MsiVectorAssignment(count: 0, messageAddress: 0x1000, messageData: 0))
    XCTAssertNil(MsiVectorAssignment(count: 3, messageAddress: 0x1000, messageData: 0))
    XCTAssertNil(MsiVectorAssignment(count: 64, messageAddress: 0x1000, messageData: 0))
    XCTAssertNil(MsiVectorAssignment(count: 4, messageAddress: 0x1001, messageData: 0x40))
    XCTAssertNil(MsiVectorAssignment(count: 4, messageAddress: 0x1000, messageData: 0x41))
  }

  func testCapabilityExposesExactConfigOffsetsAndControlEncoding() {
    let wide = msiCapability(wide: true, masking: true)
    XCTAssertEqual(wide.controlOffset, 0x42)
    XCTAssertEqual(wide.messageAddressLowOffset, 0x44)
    XCTAssertEqual(wide.messageAddressHighOffset, 0x48)
    XCTAssertEqual(wide.messageDataOffset, 0x4c)
    XCTAssertEqual(wide.controlValue(enabled: false, count: 4), 0x1a0)
    XCTAssertEqual(wide.controlValue(enabled: true, count: 4), 0x1a1)
    XCTAssertNil(wide.controlValue(enabled: true, count: 16))

    let narrow = msiCapability(wide: false, masking: false)
    XCTAssertNil(narrow.messageAddressHighOffset)
    XCTAssertEqual(narrow.messageDataOffset, 0x48)
    XCTAssertEqual(narrow.controlValue(enabled: true, count: 4), 0x21)
  }

  func testProgrammingDisablesWritesVerifiesMasksThenEnablesAndRetriesSameStep() {
    var platform = MsiTestPlatform()
    platform.failures["data"] = 1
    var programming = MsiVectorProgramming(
      capability: msiCapability(), assignment: msiAssignment())!

    XCTAssertFalse(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .writingData)
    XCTAssertEqual(platform.events, ["disable", "address", "data"])

    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .complete)
    XCTAssertEqual(
      platform.events,
      ["disable", "address", "data", "data", "count", "verify", "mask-all", "enable"])
    let count = platform.events.count
    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(platform.events.count, count)
  }

  func testProgrammingWithoutMaskingEnablesAfterVerification() {
    var platform = MsiTestPlatform()
    var programming = MsiVectorProgramming(
      capability: msiCapability(masking: false), assignment: msiAssignment())!
    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(
      platform.events, ["disable", "address", "data", "count", "verify", "enable"])
  }

  func testProgrammingRejectsUnsupportedCountsAndInconsistentGeometry() {
    XCTAssertNil(
      MsiVectorProgramming(capability: msiCapability(), assignment: msiAssignment(count: 16)))
    XCTAssertNil(
      MsiVectorProgramming(
        capability: msiCapability(wide: false),
        assignment: msiAssignment(address: 0x1_0000_0000)))
    var inconsistent = msiCapability()
    inconsistent = MsiCapability(
      offset: inconsistent.offset, capableVectorCount: inconsistent.capableVectorCount,
      uses64BitAddress: inconsistent.uses64BitAddress,
      perVectorMasking: true, maskOffset: 0x4c, pendingOffset: 0x54)
    XCTAssertNil(MsiVectorProgramming(capability: inconsistent, assignment: msiAssignment()))
  }

  func testActivationVerifiesMessageBeforeIdempotentPerVectorUnmask() {
    var platform = MsiTestPlatform()
    platform.failures["unmask-3"] = 1
    var activation = MsiVectorActivation(
      capability: msiCapability(), assignment: msiAssignment(), vector: 3)!

    XCTAssertFalse(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .unmaskingVector)
    XCTAssertEqual(platform.events, ["verify", "unmask-3"])

    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .complete)
    XCTAssertEqual(platform.events, ["verify", "unmask-3", "unmask-3"])
  }

  func testActivationWithoutMaskingIsCompleteAndRejectsForeignVector() {
    var platform = MsiTestPlatform()
    var activation = MsiVectorActivation(
      capability: msiCapability(masking: false), assignment: msiAssignment(), vector: 3)!
    XCTAssertEqual(activation.phase, .complete)
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertTrue(platform.events.isEmpty)
    XCTAssertNil(
      MsiVectorActivation(capability: msiCapability(), assignment: msiAssignment(), vector: 4))
  }

  func testRetirementDisablesThenMasksWholeBatch() {
    var platform = MsiTestPlatform()
    platform.failures["mask-all"] = 1
    var retirement = MsiVectorRetirement(
      capability: msiCapability(), assignment: msiAssignment())!
    XCTAssertFalse(retirement.advance(platform: &platform))
    XCTAssertEqual(retirement.phase, .maskingVectors)
    XCTAssertEqual(platform.events, ["disable", "mask-all"])
    XCTAssertTrue(retirement.advance(platform: &platform))
    XCTAssertEqual(platform.events, ["disable", "mask-all", "mask-all"])

    var unmaskedPlatform = MsiTestPlatform()
    var unmaskedRetirement = MsiVectorRetirement(
      capability: msiCapability(masking: false), assignment: msiAssignment())!
    XCTAssertTrue(unmaskedRetirement.advance(platform: &unmaskedPlatform))
    XCTAssertEqual(unmaskedPlatform.events, ["disable"])
  }
}
