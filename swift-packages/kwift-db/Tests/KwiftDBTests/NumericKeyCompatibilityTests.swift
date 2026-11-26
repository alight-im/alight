@testable import KwiftDB
import Testing

@Suite("Numeric key compatibility")
struct NumericKeyCompatibilityTests {
  /// The emergency legacy mode writes positive integer 43 with exponent byte
  /// 1; the specification format uses exponent byte 2. Run this test once
  /// normally and once with `KWIFTDB_TEMPORARY_LEGACY_NUMBER_KEYS=1`.
  @Test func positiveIntegerEncodingFollowsTheSelectedKeyspace() throws {
    let key = try KeyEncoder.encode(.number(Number(43)))
    let exponentByte: UInt8 = LegacyNumericKeyCompatibility.isEnabled ? 1 : 2
    #expect(key == [18, 128, exponentByte, 5, 4, 0])
    #expect(try KeyDecoder.decode(key) == .number(Number(43)))
  }
}
