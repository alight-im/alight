import XCTest

@testable import TarwinTaskCore

private func initialControlBlock(selfAddress: UInt64) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: InitialThreadControlBlockWire.byteCount)
  for index in 0..<8 {
    bytes[index] = UInt8(truncatingIfNeeded: selfAddress >> UInt64(index * 8))
  }
  return bytes
}

private func validateControlBlock(_ bytes: [UInt8], at address: UInt64) -> InitialThreadControlBlockWireAssessment {
  bytes.withUnsafeBytes { raw in
    unsafe InitialThreadControlBlockWire.validate(raw, at: address)
  }
}

final class InitialThreadControlBlockWireTests: XCTestCase {
  func testReferenceInitialBlockIsValidWithRuntimeBytesUninterpreted() {
    var bytes = initialControlBlock(selfAddress: 0x7100)
    for offset in 8..<48 { bytes[offset] = UInt8(offset * 3 + 1) }

    XCTAssertEqual(validateControlBlock(bytes, at: 0x7100), .valid)
  }

  func testShortInputIsMalformed() {
    let bytes = Array(initialControlBlock(selfAddress: 0x7100).dropLast())

    XCTAssertEqual(validateControlBlock(bytes, at: 0x7100), .refused(.byteCountMismatch(63)))
  }

  func testSelfPointerMustNameTheInputAddressExactly() {
    let bytes = initialControlBlock(selfAddress: 0x7200)

    XCTAssertEqual(
      validateControlBlock(bytes, at: 0x7100),
      .refused(.selfPointerMismatch(expected: 0x7100, actual: 0x7200)))
  }

  func testLittleEndianSelfPointerDecodingIsByteWise() {
    var bytes = initialControlBlock(selfAddress: 0)
    let value: UInt64 = 0x0102_0304_0506_0708
    for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }

    XCTAssertEqual(validateControlBlock(bytes, at: value), .valid)
  }

  func testEitherKernelReservedWordMustBeZero() {
    var first = initialControlBlock(selfAddress: 0x7100)
    first[48] = 1
    XCTAssertEqual(
      validateControlBlock(first, at: 0x7100),
      .refused(.nonzeroReserved(offset: 48, value: 1)))

    var second = initialControlBlock(selfAddress: 0x7100)
    second[56] = 1
    XCTAssertEqual(
      validateControlBlock(second, at: 0x7100),
      .refused(.nonzeroReserved(offset: 56, value: 1)))
  }

  func testLongerCopiedInputIsNotTheExactControlBlock() {
    var bytes = initialControlBlock(selfAddress: 0x7100)
    bytes.append(0xff)

    XCTAssertEqual(validateControlBlock(bytes, at: 0x7100), .refused(.byteCountMismatch(65)))
  }
}
