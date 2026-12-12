import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class PresenceWireEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x2000

  private func optionsRecord(
    rights: UInt64 = 1, lifetime: UInt64 = 0, flags: UInt64 = 0,
    forProcess: UInt64 = 0, startLocation: UInt64 = 0,
    nameAddress: UInt64 = 0, nameCount: UInt64 = 0,
    kindsAddress: UInt64 = 0, kindsCount: UInt64 = 0,
    titleAddress: UInt64 = 0, titleCount: UInt64 = 0,
    reserved10: UInt64 = 0, reserved11: UInt64 = 0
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
    put(nameAddress, at: 4)
    put(nameCount, at: 5)
    put(kindsAddress, at: 6)
    put(kindsCount, at: 7)
    put(titleAddress, at: 8)
    put(titleCount, at: 9)
    put(reserved10, at: 10)
    put(reserved11, at: 11)
    return bytes
  }

  private func assessOptions(
    _ record: [UInt8]?
  ) -> PresencePickerContentsAssessment {
    guard let record else {
      return assessPickerOptionsContents(copied: nil, userRange: userRange)
    }
    return record.withUnsafeBytes { raw in
      assessPickerOptionsContents(copied: raw, userRange: userRange)
    }
  }

  func testGrantRequestWireRightsLifetimeAndTokenSpan() {
    XCTAssertEqual(
      assessGrantRequestWire(rights: 1, lifetime: 0, tokenAddress: 0x1000, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessGrantRequestWire(rights: 0, lifetime: 0, tokenAddress: 0x1000, userRange: userRange),
      .refused(.emptyRights))
    XCTAssertEqual(
      assessGrantRequestWire(
        rights: 1 << 32, lifetime: 0, tokenAddress: 0x1000, userRange: userRange),
      .refused(.rightsOutsideValidMask(1 << 32)))
    XCTAssertEqual(
      assessGrantRequestWire(rights: 1, lifetime: 2, tokenAddress: 0x1000, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessGrantRequestWire(rights: 1, lifetime: 3, tokenAddress: 0x1000, userRange: userRange),
      .refused(.unknownLifetime(3)))
    XCTAssertEqual(
      assessGrantRequestWire(rights: 1, lifetime: 0, tokenAddress: 0x1ff0, userRange: userRange),
      .refused(.invalidTokenSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessGrantRequestWire(rights: 1, lifetime: 0, tokenAddress: 0, userRange: userRange),
      .refused(.invalidTokenSpan(.belowUserRange)))
  }

  func testPickerPresentWireModeAndFixedSpans() {
    XCTAssertEqual(
      assessPickerPresentWire(
        mode: 0, optionsAddress: 0x1000, tokenAddress: 0x1100, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessPickerPresentWire(
        mode: 5, optionsAddress: 0x1000, tokenAddress: 0x1100, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessPickerPresentWire(
        mode: 6, optionsAddress: 0x1000, tokenAddress: 0x1100, userRange: userRange),
      .refused(.unknownPickerMode(6)))
    XCTAssertEqual(
      assessPickerPresentWire(
        mode: 0, optionsAddress: 0x1fb0, tokenAddress: 0x1100, userRange: userRange),
      .refused(.invalidOptionsSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessPickerPresentWire(
        mode: 0, optionsAddress: 0x1000, tokenAddress: 0x1ff8, userRange: userRange),
      .refused(.invalidTokenSpan(.extendsBeyondUserEnd)))
  }

  func testPickerContentsScalarVocabulariesAndReservedWords() {
    XCTAssertEqual(
      assessOptions(optionsRecord()), .valid(rights: 1, lifetime: 0, flags: 0))
    XCTAssertEqual(
      assessOptions(optionsRecord(rights: 0xffff_ffff, lifetime: 2, flags: 3)),
      .valid(rights: 0xffff_ffff, lifetime: 2, flags: 3))
    XCTAssertEqual(assessOptions(nil), .refused(.copyFailed))
    XCTAssertEqual(assessOptions(optionsRecord(rights: 0)), .refused(.emptyRights))
    XCTAssertEqual(
      assessOptions(optionsRecord(rights: 1 << 32)),
      .refused(.rightsOutsideValidMask(1 << 32)))
    XCTAssertEqual(
      assessOptions(optionsRecord(lifetime: 3)), .refused(.unknownLifetime(3)))
    XCTAssertEqual(
      assessOptions(optionsRecord(flags: 4)), .refused(.flagsOutsideWireMask(4)))
    XCTAssertEqual(
      assessOptions(optionsRecord(reserved10: 1)),
      .refused(.reservedWordNonzero(index: 10, value: 1)))
    XCTAssertEqual(
      assessOptions(optionsRecord(reserved11: 7)),
      .refused(.reservedWordNonzero(index: 11, value: 7)))
  }

  func testPickerContentsTextBufferSpans() {
    XCTAssertEqual(
      assessOptions(optionsRecord(nameAddress: 0x1200, nameCount: 8)),
      .valid(rights: 1, lifetime: 0, flags: 0))
    // A zero-length text is valid at every address, including zero.
    XCTAssertEqual(
      assessOptions(optionsRecord(nameAddress: 0, nameCount: 0, kindsCount: 0, titleCount: 0)),
      .valid(rights: 1, lifetime: 0, flags: 0))
    XCTAssertEqual(
      assessOptions(optionsRecord(nameCount: 4097)),
      .refused(.textTooLong(.suggestedName, 4097)))
    XCTAssertEqual(
      assessOptions(optionsRecord(nameAddress: 0x1001, nameCount: 4096)),
      .refused(.invalidTextSpan(.suggestedName, .extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessOptions(optionsRecord(kindsAddress: 0x800, kindsCount: 4)),
      .refused(.invalidTextSpan(.allowedKinds, .belowUserRange)))
    XCTAssertEqual(
      assessOptions(optionsRecord(titleAddress: 0x1ff0, titleCount: 0x20)),
      .refused(.invalidTextSpan(.title, .extendsBeyondUserEnd)))
  }

  func testPresenceOutputWireWidthAndZeroCountRule() {
    XCTAssertEqual(
      assessPresenceOutputWire(address: 0, byteCount: 0, userRange: userRange), .valid)
    XCTAssertEqual(
      assessPresenceOutputWire(address: 0x1000, byteCount: 100, userRange: userRange), .valid)
    XCTAssertEqual(
      assessPresenceOutputWire(
        address: 0x1000, byteCount: UInt64(UInt32.max) + 1, userRange: userRange),
      .refused(.outputTooWide(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessPresenceOutputWire(address: 0x1f00, byteCount: 0x101, userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testAuthorizationRequestWireNamesParametersAndToken() {
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 14,
        parametersAddress: 0x1100, parametersCount: 40,
        tokenAddress: 0x1200, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 0,
        parametersAddress: 0, parametersCount: 0,
        tokenAddress: 0x1200, userRange: userRange),
      .refused(.emptyText(.capability)))
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 4097,
        parametersAddress: 0, parametersCount: 0,
        tokenAddress: 0x1200, userRange: userRange),
      .refused(.textTooLong(.capability)))
    // Zero-length parameters are valid at every address.
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 14,
        parametersAddress: 0, parametersCount: 0,
        tokenAddress: 0x1200, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 14,
        parametersAddress: 0x1000, parametersCount: 65_537,
        tokenAddress: 0x1200, userRange: userRange),
      .refused(.parametersTooLong(65_537)))
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 14,
        parametersAddress: 0x1f00, parametersCount: 0x200,
        tokenAddress: 0x1200, userRange: userRange),
      .refused(.invalidParametersSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessAuthorizationRequestWire(
        capabilityAddress: 0x1000, capabilityCount: 14,
        parametersAddress: 0, parametersCount: 0,
        tokenAddress: 0x2000, userRange: userRange),
      .refused(.invalidTokenSpan(.startsAtOrAboveUserEnd)))
  }

  func testSettingsRedirectWireNameAndToken() {
    XCTAssertEqual(
      assessSettingsRedirectWire(
        settingAddress: 0x1000, settingCount: 20, tokenAddress: 0x1100, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessSettingsRedirectWire(
        settingAddress: 0x1000, settingCount: 0, tokenAddress: 0x1100, userRange: userRange),
      .refused(.emptyText(.setting)))
    XCTAssertEqual(
      assessSettingsRedirectWire(
        settingAddress: 0x1000, settingCount: 4097, tokenAddress: 0x1100, userRange: userRange),
      .refused(.textTooLong(.setting)))
    XCTAssertEqual(
      assessSettingsRedirectWire(
        settingAddress: 0x1001, settingCount: 4096, tokenAddress: 0x1100, userRange: userRange),
      .refused(.invalidTextSpan(.setting, .extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessSettingsRedirectWire(
        settingAddress: 0x1000, settingCount: 4, tokenAddress: 0x1ff8, userRange: userRange),
      .refused(.invalidTokenSpan(.extendsBeyondUserEnd)))
  }
}
