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

@Suite("Exact integer numbers and text keys")
struct ExactIntegerAndTextKeyTests {
  /// An integer's number is its exact decimal value: trailing zeroes move
  /// into the scale exactly as parsing the same spelling normalizes them.
  @Test func integerInitializationMatchesParsing() throws {
    #expect(Number(Int64(0)) == (try Number("0")))
    #expect(Number(Int64(1000)) == (try Number("1000")))
    #expect(Number(Int64(-12000)) == (try Number("-12000")))
    #expect(Number(Int64.max) == (try Number("9223372036854775807")))
    #expect(Number(Int64.min) == (try Number("-9223372036854775808")))
    #expect(Number(Int64(7)) == (try Number("7")))
  }

  /// The text-only tuple encoding is byte-for-byte the throwing tuple
  /// encoding of the same components as text values.
  @Test func textTupleEncodingMatchesTheGeneralEncoding() throws {
    let components = ["c", "table", "a name with spaces", "", "ünïcode"]
    let texts = KeyEncoder.encodeTextTuple(components)
    let general = try KeyEncoder.encodeTuple(components.map { .text($0) })
    #expect(texts == general)
  }
}
