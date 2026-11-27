@testable import KwiftDB
import Testing

@Suite("Number key encoding")
struct NumberKeyEncodingTests {
  /// Positive integer 43 has the digits-left exponent 2, so its key carries
  /// exponent byte 2 (a pre-2026-11-26 build wrote 1; migration 1 in
  /// Harmony moved those keys).
  @Test func positiveIntegerUsesTheSpecificationExponent() throws {
    let key = try KeyEncoder.encode(.number(Number(43)))
    #expect(key == [18, 128, 2, 5, 4, 0])
    #expect(try KeyDecoder.decode(key) == .number(Number(43)))
  }
}
