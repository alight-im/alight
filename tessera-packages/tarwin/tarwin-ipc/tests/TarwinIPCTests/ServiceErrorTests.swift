import TarwinIPC
import XCTest

private func serviceMessage(
  transaction: UInt64 = 0x0102_0304_0506_0708,
  messageFlags: UInt32 = 3,
  body: [UInt8]
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 24) + body
  for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> (index * 8)) }
  for index in 0..<4 { bytes[16 + index] = UInt8(truncatingIfNeeded: messageFlags >> (index * 8)) }
  return bytes
}

private func errorBody(
  code: UInt32 = 24, subsystem: UInt16 = 6, flags: UInt16 = 4, detail: UInt64 = 0
) -> [UInt8] {
  var body = [UInt8](repeating: 0, count: 16)
  for index in 0..<4 { body[index] = UInt8(truncatingIfNeeded: code >> (index * 8)) }
  body[4] = UInt8(truncatingIfNeeded: subsystem)
  body[5] = UInt8(truncatingIfNeeded: subsystem >> 8)
  body[6] = UInt8(truncatingIfNeeded: flags)
  body[7] = UInt8(truncatingIfNeeded: flags >> 8)
  for index in 0..<8 { body[8 + index] = UInt8(truncatingIfNeeded: detail >> (index * 8)) }
  return body
}

final class ServiceErrorTests: XCTestCase {
  func testWireExactnessIsBehaviorOfTheStructuredErrorContract() {
    XCTAssertTrue(ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0).isWireExact)
    XCTAssertTrue(ServiceWireError(code: 24, subsystem: 2, flags: 4, detail: 0).isWireExact)
    XCTAssertFalse(ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0).isWireExact)
    XCTAssertFalse(ServiceWireError(code: 24, subsystem: 2, flags: 4, detail: 1).isWireExact)
    XCTAssertFalse(ServiceWireError(code: 0, subsystem: 2, flags: 0, detail: 0).isWireExact)
  }

  func testWellFormedErrorReplyDecodesLittleEndianFieldsExactly() {
    serviceMessage(body: errorBody()).withUnsafeBytes { bytes in
      XCTAssertEqual(
        serviceResponseError(bytes),
        ServiceWireError(
          code: 24, subsystem: 6, flags: 4, detail: 0))
    }
  }

  func testMalformedErrorRepliesRemainPayloadRatherThanKernelErrors() {
    var cases: [[UInt8]] = []
    cases.append(serviceMessage(messageFlags: 1, body: errorBody()))  // ERROR clear
    cases.append(serviceMessage(messageFlags: 2, body: errorBody()))  // RESPONSE clear
    cases.append(serviceMessage(transaction: 0, body: errorBody()))
    cases.append(serviceMessage(body: Array(errorBody().dropLast())))
    cases.append(serviceMessage(body: errorBody() + [0]))
    cases.append(serviceMessage(body: errorBody(code: 0)))
    // ShouldWait is retryable by definition: omitting that implied flag or
    // inventing another one makes the structured error ambiguous (EX-201).
    cases.append(serviceMessage(body: errorBody(flags: 0)))
    cases.append(serviceMessage(body: errorBody(flags: 4 | 8)))
    // ShouldWait's contract has no detail word.
    cases.append(serviceMessage(body: errorBody(detail: 1)))
    for message in cases {
      message.withUnsafeBytes { XCTAssertNil(serviceResponseError($0)) }
    }
  }

  func testCompletionCopiesServiceErrorWithoutResultHandles() {
    serviceMessage(body: errorBody()).withUnsafeBytes { bytes in
      let packet = serviceCallCompletion(response: bytes, byteCount: 40, handleCount: 2)
      XCTAssertEqual(packet.error, 24)
      XCTAssertEqual(packet.subsystem, 6)
      XCTAssertEqual(packet.errorFlags, 4)
      XCTAssertEqual(packet.detail, 0)
      XCTAssertEqual(packet.result0, 0)
      XCTAssertEqual(packet.result1, 0)
    }
  }

  func testOrdinaryCompletionReportsCopiedCounts() {
    serviceMessage(messageFlags: 1, body: [UInt8](repeating: 9, count: 16)).withUnsafeBytes { bytes in
      let packet = serviceCallCompletion(response: bytes, byteCount: 40, handleCount: 3)
      XCTAssertEqual(packet.error, 0)
      XCTAssertEqual(packet.subsystem, 0)
      XCTAssertEqual(packet.detail, 0)
      XCTAssertEqual(packet.result0, 40)
      XCTAssertEqual(packet.result1, 3)
    }
  }
}
