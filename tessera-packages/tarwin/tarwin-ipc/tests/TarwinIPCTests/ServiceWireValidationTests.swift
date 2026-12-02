import TarwinIPC
import XCTest

private func wireBytes(transaction: UInt64, flags: UInt32, count: Int = 24) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: count)
  guard count >= 20 else { return bytes }
  for index in 0..<min(8, count) {
    bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8))
  }
  for index in 0..<4 where 16 + index < count {
    bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> UInt32(index * 8))
  }
  return bytes
}

final class ServiceWireValidationTests: XCTestCase {
  private func requestValid(_ bytes: [UInt8], transaction: UInt64) -> Bool {
    bytes.withUnsafeBytes {
      serviceRequestTransactionValid($0, transaction: transaction)
    }
  }

  private func replyValid(_ bytes: [UInt8], transaction: UInt64) -> Bool {
    bytes.withUnsafeBytes {
      serviceReplyTransactionValid($0, transaction: transaction)
    }
  }

  func testRequestHeaderShape() {
    XCTAssertTrue(requestValid(wireBytes(transaction: 7, flags: 0), transaction: 7))
    XCTAssertFalse(requestValid(wireBytes(transaction: 7, flags: 0, count: 23), transaction: 7))
    XCTAssertFalse(requestValid(wireBytes(transaction: 8, flags: 0), transaction: 7))
    XCTAssertFalse(requestValid(wireBytes(transaction: 7, flags: 1), transaction: 7))
    XCTAssertFalse(requestValid(wireBytes(transaction: 7, flags: 2), transaction: 7))
    XCTAssertFalse(requestValid(wireBytes(transaction: 7, flags: 4), transaction: 7))
  }


  func testResponseTransactionRecognizerRejectsEvents() {
    wireBytes(transaction: 7, flags: 5).withUnsafeBytes { bytes in
      XCTAssertNil(serviceResponseTransaction(bytes))
    }
    wireBytes(transaction: 7, flags: 3).withUnsafeBytes { bytes in
      XCTAssertEqual(serviceResponseTransaction(bytes), 7)
    }
  }

  func testReplyHeaderShape() {
    XCTAssertTrue(replyValid(wireBytes(transaction: 7, flags: 1), transaction: 7))
    XCTAssertTrue(replyValid(wireBytes(transaction: 7, flags: 3), transaction: 7))
    XCTAssertFalse(replyValid(wireBytes(transaction: 7, flags: 1, count: 23), transaction: 7))
    XCTAssertFalse(replyValid(wireBytes(transaction: 8, flags: 1), transaction: 7))
    XCTAssertFalse(replyValid(wireBytes(transaction: 7, flags: 0), transaction: 7))
    XCTAssertFalse(replyValid(wireBytes(transaction: 7, flags: 5), transaction: 7))
  }
}
