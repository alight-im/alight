import TarwinDevice
import TarwinDeviceKit
import XCTest

final class PciL1SubstateCapabilitiesTests: XCTestCase {
  private func header(_ next: UInt32 = 0, version: UInt32 = 1) -> UInt32 {
    0x001e | version << 16 | next << 20
  }

  private func validSpace(next: UInt32 = 0) -> [UInt32: UInt32] {
    var words: [UInt32: UInt32] = [0x100: header(next)]
    // Every substate support bit, aggregate support, 17 µs common-mode
    // restore, T_POWER_ON scale 2 and value 3 (300 µs).
    words[0x104] = 0x1f | 17 << 8 | 2 << 16 | 3 << 19
    // ASPM L1.1/L1.2 enabled, programmed common-mode restore 20 µs,
    // threshold value 138 at scale 2.
    words[0x108] = 0xc | 20 << 8 | 138 << 16 | 2 << 29
    // Programmed T_POWER_ON scale 2, value 1 (100 µs).
    words[0x10c] = 2 | 1 << 3
    return words
  }

  private func discover(
    _ words: [UInt32: UInt32]
  ) -> Result<PciL1SubstateConfigurationFacts, PciL1SubstateDiscoveryRejection> {
    PciL1SubstateConfigurationFacts.discover { words[$0] ?? 0 }
  }

  func testValidDiscoveryPreservesExactSupportTimingAndControlState() {
    switch discover(validSpace()) {
    case .success(let facts):
      guard let capability = facts.capability else { return XCTFail("L1 PM Substates absent") }
      XCTAssertEqual(capability.offset, 0x100)
      XCTAssertTrue(capability.pciPmL12Supported)
      XCTAssertTrue(capability.pciPmL11Supported)
      XCTAssertTrue(capability.aspmL12Supported)
      XCTAssertTrue(capability.aspmL11Supported)
      XCTAssertTrue(capability.l1PmSubstatesSupported)
      XCTAssertEqual(capability.portCommonModeRestoreMicroseconds, 17)
      XCTAssertEqual(capability.portPowerOnScale, 2)
      XCTAssertEqual(capability.portPowerOnValue, 3)
      XCTAssertFalse(capability.pciPmL12Enabled)
      XCTAssertFalse(capability.pciPmL11Enabled)
      XCTAssertTrue(capability.aspmL12Enabled)
      XCTAssertTrue(capability.aspmL11Enabled)
      XCTAssertEqual(capability.programmedCommonModeRestoreMicroseconds, 20)
      XCTAssertEqual(capability.ltrThresholdValue, 138)
      XCTAssertEqual(capability.ltrThresholdScale, 2)
      XCTAssertEqual(capability.programmedPowerOnScale, 2)
      XCTAssertEqual(capability.programmedPowerOnValue, 1)
      XCTAssertEqual(facts.timingCapability?.commonModeRestoreMicroseconds, 17)
      XCTAssertEqual(facts.timingCapability?.powerOnMicroseconds, 300)
    case .failure(let rejection):
      XCTFail("valid L1 PM Substates capability rejected: \(rejection)")
    }
  }

  func testAbsentCapabilityIsExactEmptyEvidence() {
    switch PciL1SubstateConfigurationFacts.discover(read: { offset in
      offset == 0x100 ? 0x0001_000d : 0
    }) {
    case .success(let facts): XCTAssertNil(facts.capability)
    case .failure(let rejection): XCTFail("ACS-only chain rejected: \(rejection)")
    }
  }

  func testCapabilityWithoutAggregateSupportHasNoTimingInput() {
    var words = validSpace()
    words[0x104] = 0
    words[0x108] = 0
    words[0x10c] = 0
    switch discover(words) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.l1PmSubstatesSupported, false)
      XCTAssertNil(facts.timingCapability)
    case .failure(let rejection):
      XCTFail("exact no-substate capability rejected: \(rejection)")
    }
  }

  func testMalformedReservedBitsAndScaleEncodingsAreRejected() {
    for mutate in [
      { (words: inout [UInt32: UInt32]) in words[0x104] = (words[0x104] ?? 0) | 0x20 },
      { (words: inout [UInt32: UInt32]) in words[0x104] = (words[0x104] ?? 0) | 1 << 18 },
      { (words: inout [UInt32: UInt32]) in words[0x104] = (words[0x104] ?? 0) | 1 << 24 },
      { (words: inout [UInt32: UInt32]) in words[0x104] = 0x10 | 3 << 16 },
      { (words: inout [UInt32: UInt32]) in words[0x104] = 0x1 },
      { (words: inout [UInt32: UInt32]) in words[0x108] = (words[0x108] ?? 0) | 0x10 },
      { (words: inout [UInt32: UInt32]) in words[0x108] = (words[0x108] ?? 0) | 1 << 28 },
      { (words: inout [UInt32: UInt32]) in words[0x108] = 6 << 29 },
      { (words: inout [UInt32: UInt32]) in words[0x10c] = (words[0x10c] ?? 0) | 4 },
      { (words: inout [UInt32: UInt32]) in words[0x10c] = (words[0x10c] ?? 0) | 1 << 8 },
      { (words: inout [UInt32: UInt32]) in words[0x10c] = 3 },
    ] {
      var words = validSpace()
      mutate(&words)
      switch discover(words) {
      case .success: XCTFail("malformed L1 PM Substates register evidence accepted")
      case .failure(let rejection): XCTAssertEqual(rejection, .malformedL1SubstateCapability)
      }
    }
  }

  func testUnsupportedButEnabledDynamicStateIsPreservedExactly() {
    var words = validSpace()
    words[0x104] = 0x10 | 17 << 8
    words[0x108] = 0xf
    words[0x10c] = 0
    switch discover(words) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.control1Register, 0xf)
      XCTAssertTrue(facts.capability?.aspmL12Enabled == true)
      XCTAssertFalse(facts.capability?.aspmL12Supported == true)
    case .failure(let rejection):
      XCTFail("unsupported enable sample rejected: \(rejection)")
    }
  }

  func testDuplicateCapabilitiesAreAmbiguousEvidence() {
    var words = validSpace(next: 0x120)
    words[0x120] = header()
    words[0x124] = validSpace()[0x104]
    words[0x128] = validSpace()[0x108]
    words[0x12c] = validSpace()[0x10c]
    switch discover(words) {
    case .success: XCTFail("duplicate L1 PM Substates capabilities accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .duplicateCapabilities)
    }
  }

  func testAHeaderInsideTheFixedRegisterBlockRejectsTheChain() {
    var words = validSpace(next: 0x108)
    words[0x108] = 0x0001_000f
    switch discover(words) {
    case .success: XCTFail("capability header inside the L1 PM Substates block accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
    }
  }

  func testACapabilityExactlyAfterTheFixedRegisterBlockIsAccepted() {
    var words = validSpace(next: 0x110)
    words[0x110] = 0x0001_000f
    words[0x114] = 0
    switch discover(words) {
    case .success(let facts): XCTAssertEqual(facts.capability?.offset, 0x100)
    case .failure(let rejection): XCTFail("adjacent capability rejected: \(rejection)")
    }
  }

  private func facts(capability capabilityWord: UInt32) -> PciL1SubstateConfigurationFacts {
    var words = validSpace()
    words[0x104] = capabilityWord
    switch discover(words) {
    case .success(let facts): return facts
    case .failure(let rejection):
      XCTFail("test capability rejected: \(rejection)")
      return PciL1SubstateConfigurationFacts(capability: nil)
    }
  }

  func testLinkIntersectionKeepsOnlyCommonSupportAndComputesTiming() {
    let upstream = facts(capability: 0x1f | 17 << 8 | 2 << 16 | 3 << 19)
    let downstream = facts(capability: 0x1f | 20 << 8 | 1 << 16 | 10 << 19)
    let support = pciL1SubstateLinkSupport(
      upstream: upstream, downstream: downstream, downstreamLtrPath: true)
    XCTAssertTrue(support.pciPmL11)
    XCTAssertTrue(support.pciPmL12)
    XCTAssertTrue(support.aspmL11)
    XCTAssertTrue(support.aspmL12)
    XCTAssertEqual(support.timing?.commonModeRestoreMicroseconds, 20)
    XCTAssertEqual(support.timing?.powerOnMicroseconds, 300)
    XCTAssertEqual(support.timing?.control2, 2 | 3 << 3)
  }

  func testLinkIntersectionDropsOneSidedSupportAndRequiresLtrForAspmL12() {
    let upstream = facts(capability: 0x1f | 17 << 8)
    let downstream = facts(capability: 0x1d | 17 << 8)
    let withoutLtr = pciL1SubstateLinkSupport(
      upstream: upstream, downstream: downstream, downstreamLtrPath: false)
    XCTAssertTrue(withoutLtr.pciPmL11)
    XCTAssertTrue(withoutLtr.pciPmL12)
    XCTAssertFalse(withoutLtr.aspmL11)
    XCTAssertFalse(withoutLtr.aspmL12)
    XCTAssertNotNil(withoutLtr.timing)

    let withLtr = pciL1SubstateLinkSupport(
      upstream: upstream, downstream: downstream, downstreamLtrPath: true)
    XCTAssertFalse(withLtr.aspmL11)
    XCTAssertTrue(withLtr.aspmL12)
  }

  func testLinkIntersectionIsEmptyWithoutCapabilitiesOrAggregateSupport() {
    let capable = facts(capability: 0x1f | 17 << 8)
    let absent = PciL1SubstateConfigurationFacts(capability: nil)
    XCTAssertTrue(
      pciL1SubstateLinkSupport(
        upstream: absent, downstream: capable, downstreamLtrPath: true).isEmpty)
    let aggregateAbsent = facts(capability: 0)
    XCTAssertTrue(
      pciL1SubstateLinkSupport(
        upstream: capable, downstream: aggregateAbsent, downstreamLtrPath: true).isEmpty)
  }

  func testWrongVersionOrTruncatedEndRejectsEvidence() {
    var wrongVersion = validSpace()
    wrongVersion[0x100] = header(version: 2)
    switch discover(wrongVersion) {
    case .success: XCTFail("unknown L1 PM Substates version accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedL1SubstateCapability)
    }

    var truncated = validSpace()
    truncated.removeValue(forKey: 0x10c)
    switch PciL1SubstateConfigurationFacts.discover(read: { offset in
      offset == 0x10c ? nil : truncated[offset] ?? 0
    }) {
    case .success: XCTFail("missing Control 2 read accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedConfigurationRead)
    }
  }
}
