import TarwinTaskCore
import XCTest

final class ExceptionControlScalarContractTests: XCTestCase {
  private func assessBind(_ words: [UInt64]) -> ExceptionControlScalarAssessment {
    words.withUnsafeBufferPointer { ExceptionControlScalarContract.assessBind(words: $0) }
  }

  private func assessUnbind(_ words: [UInt64]) -> ExceptionControlScalarAssessment {
    words.withUnsafeBufferPointer { ExceptionControlScalarContract.assessUnbind(words: $0) }
  }

  private func assessAnswer(_ words: [UInt64]) -> ExceptionControlScalarAssessment {
    words.withUnsafeBufferPointer { ExceptionControlScalarContract.assessAnswer(words: $0) }
  }

  func testBindUsesExactResourceSubjectChannelOrder() {
    guard case .valid(let operation) = assessBind([1, 2, 3]) else {
      return XCTFail("valid bind scalar input refused")
    }
    XCTAssertEqual(operation, .bind(resource: 1, subject: 2, channel: 3))
    for words in [[], [1, 2], [1, 2, 3, 4]] as [[UInt64]] {
      guard case .refused = assessBind(words) else {
        return XCTFail("malformed bind scalar input \(words) accepted")
      }
    }
  }

  func testUnbindUsesExactResourceSubjectOrder() {
    guard case .valid(let operation) = assessUnbind([1, 2]) else {
      return XCTFail("valid unbind scalar input refused")
    }
    XCTAssertEqual(operation, .unbind(resource: 1, subject: 2))
    for words in [[], [1], [1, 2, 3]] as [[UInt64]] {
      guard case .refused = assessUnbind(words) else {
        return XCTFail("malformed unbind scalar input \(words) accepted")
      }
    }
  }

  func testAnswerUsesExactOrderAndClosedResponseDomain() {
    for response in 0...ExceptionControlScalarContract.maximumResponse {
      guard case .valid(let operation) = assessAnswer([4, 5, 6, response]) else {
        XCTFail("valid answer response \(response) refused")
        continue
      }
      XCTAssertEqual(operation, .answer(channel: 4, thread: 5, exchange: 6, response: response))
    }
    for words in [[], [4, 5, 6], [4, 5, 6, 0, 0], [4, 5, 6, 3], [4, 5, 6, .max]] as [[UInt64]] {
      guard case .refused = assessAnswer(words) else {
        return XCTFail("malformed answer scalar input \(words) accepted")
      }
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    var words: [UInt64] = [.max, .max, .max, .max]
    XCTAssertTrue(words.withUnsafeMutableBufferPointer {
      ExceptionControlScalarContract.writeArguments(
        .answer(channel: 4, thread: 5, exchange: 6, response: 2), into: $0)
    })
    XCTAssertEqual(words, [4, 5, 6, 2])

    var short: [UInt64] = [.max]
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      ExceptionControlScalarContract.writeArguments(.bind(resource: 1, subject: 2, channel: 3), into: $0)
    })
    XCTAssertEqual(short, [.max])

    var unbind: [UInt64] = [.max, .max]
    XCTAssertTrue(unbind.withUnsafeMutableBufferPointer {
      ExceptionControlScalarContract.writeArguments(.unbind(resource: 8, subject: 9), into: $0)
    })
    XCTAssertEqual(unbind, [8, 9])
  }
}
