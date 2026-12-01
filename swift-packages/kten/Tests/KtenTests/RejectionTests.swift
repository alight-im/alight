import Foundation
import Kten
import Testing

@Suite("Kten binary rejection")
struct RejectionTests {
  /// The five-byte marker and version every document starts with.
  private let header: [UInt8] = [0x4b, 0x54, 0x45, 0x4e, 1]

  private func document(_ payload: [UInt8]) -> Data {
    Data(header + payload)
  }

  @Test func aDocumentWithoutTheFormatMarkerIsRefused() {
    #expect(throws: KtenError.invalidHeader) { try KtenBinaryCodec.decode(Data([0, 1, 2, 3, 1, 0])) }
  }

  @Test func aDocumentWithAnUnknownVersionIsRefused() {
    #expect(throws: KtenError.unsupportedVersion(2)) { try KtenBinaryCodec.decode(Data([0x4b, 0x54, 0x45, 0x4e, 2, 0])) }
  }

  @Test func bytesAfterTheRootValueAreRefused() {
    #expect(throws: KtenError.trailingBytes) { try KtenBinaryCodec.decode(document([0, 0])) }
  }

  @Test func aValueCutShortIsRefused() {
    // A string tag announcing three bytes with only one present.
    #expect(throws: KtenError.truncatedInput) { try KtenBinaryCodec.decode(document([6, 3, 0x61])) }
  }

  @Test func anUnknownValueTagIsRefused() {
    #expect(throws: KtenError.invalidTag(42)) { try KtenBinaryCodec.decode(document([42])) }
  }

  @Test func aStringThatIsNotUTF8IsRefused() {
    // 0xff is never valid UTF-8.
    #expect(throws: KtenError.invalidUTF8) { try KtenBinaryCodec.decode(document([6, 1, 0xff])) }
  }

  @Test func anObjectWithTheSameKeyTwiceIsRefused() {
    // Object of two members, both named "a", both null.
    let payload: [UInt8] = [9, 2, 1, 0x61, 0, 1, 0x61, 0]
    #expect(throws: KtenError.duplicateKey("a")) { try KtenBinaryCodec.decode(document(payload)) }
  }

  @Test func anObjectWithKeysOutOfSortedOrderIsRefused() {
    // Object of two members, "b" before "a"; an encoder always writes "a" first.
    let payload: [UInt8] = [9, 2, 1, 0x62, 0, 1, 0x61, 0]
    #expect(throws: KtenError.nonCanonicalEncoding) { try KtenBinaryCodec.decode(document(payload)) }
  }

  @Test func aLengthSpelledWithMoreVarintBytesThanNeededIsRefused() {
    // String length 1 spelled over two groups (0x81, 0x00) instead of one.
    let payload: [UInt8] = [6, 0x81, 0x00, 0x61]
    #expect(throws: KtenError.nonCanonicalEncoding) { try KtenBinaryCodec.decode(document(payload)) }
  }

  @Test func aLengthOfOneVarintByteDecodes() throws {
    #expect(try KtenBinaryCodec.decode(document([6, 1, 0x61])) == .string("a"))
  }

  @Test func nestingBeyondTheDepthLimitIsRefused() {
    // Six hundred nested one-element arrays, each one level deeper than the last.
    var payload: [UInt8] = []
    for _ in 0..<600 { payload.append(contentsOf: [8, 1]) }
    payload.append(0)
    #expect(throws: KtenError.nestingLimitExceeded) { try KtenBinaryCodec.decode(document(payload)) }
  }

  @Test func encodingNestingBeyondTheDepthLimitIsRefused() {
    var value = KtenValue.null
    for _ in 0..<600 { value = .array([value]) }
    #expect(throws: KtenError.nestingLimitExceeded) { try KtenBinaryCodec.encode(value) }
  }

  @Test func nestingInsideTheDepthLimitRoundTrips() throws {
    var value = KtenValue.null
    for _ in 0..<100 { value = .array([value]) }
    #expect(try KtenBinaryCodec.decode(KtenBinaryCodec.encode(value)) == value)
  }

  @Test func manyMemberObjectsKeepTheirSortedOrderRoundTripping() throws {
    let object = KtenValue.object([
      "zebra": .null, "apple": .signed(1), "middle": .bool(true), "aardvark": .string("x"),
    ])
    #expect(try KtenBinaryCodec.decode(KtenBinaryCodec.encode(object)) == object)
  }
}
