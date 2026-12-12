import TarwinTaskCore
import XCTest

final class ThreadManagementScalarContractTests: XCTestCase {
  private func assessSetQos(_ words: [UInt64]) -> ThreadManagementScalarAssessment {
    words.withUnsafeBufferPointer { ThreadManagementScalarContract.assessSetQos(words: $0) }
  }

  private func assessRealtime(_ words: [UInt64]) -> ThreadManagementScalarAssessment {
    words.withUnsafeBufferPointer { ThreadManagementScalarContract.assessSetRealtime(words: $0) }
  }

  private func assessKill(_ words: [UInt64]) -> ThreadManagementScalarAssessment {
    words.withUnsafeBufferPointer { ThreadManagementScalarContract.assessKill(words: $0) }
  }

  func testSetQosUsesExactThreadThenQosOrderAndClosedDomain() {
    guard case .valid(let operation) = assessSetQos([77, 5]) else {
      return XCTFail("valid QoS scalar input refused")
    }
    XCTAssertEqual(operation, .setQos(thread: 77, qos: 5))

    for words in [[], [77], [77, 0, 0], [77, 6], [77, UInt64(UInt32.max) + 1]] as [[UInt64]] {
      guard case .refused = assessSetQos(words) else {
        return XCTFail("malformed QoS scalar input \(words) accepted")
      }
    }
  }

  func testRealtimeUsesCanonicalContractBeforeObjectEvidence() {
    guard case .valid(let operation) = assessRealtime([9, 100, 20, 50]) else {
      return XCTFail("valid realtime scalar input refused")
    }
    guard case .setRealtime(let thread, let policy) = operation else {
      return XCTFail("valid realtime input projected as another operation")
    }
    XCTAssertEqual(thread, 9)
    XCTAssertEqual(policy.period, 100)
    XCTAssertEqual(policy.computation, 20)
    XCTAssertEqual(policy.constraint, 50)
    XCTAssertEqual(policy.reservationPpb, 200_000_000)

    for words in [
      [], [9, 100, 20, 50, 0],
      [9, 0, 20, 20],
      [9, 100, 0, 20],
      [9, 100, 60, 50],
      [9, 100, 120, 150],
    ] as [[UInt64]] {
      guard case .refused = assessRealtime(words) else {
        return XCTFail("malformed realtime scalar input \(words) accepted")
      }
    }
  }

  func testKillRequiresExactlyOneOpaqueThreadWord() {
    guard case .valid(let operation) = assessKill([0]) else {
      return XCTFail("zero handle failed scalar assessment before object proof")
    }
    XCTAssertEqual(operation, .kill(thread: 0))
    for words in [[], [1, 2]] as [[UInt64]] {
      guard case .refused = assessKill(words) else {
        return XCTFail("malformed kill scalar input \(words) accepted")
      }
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    var words: [UInt64] = [.max, .max, .max, .max]
    let validPolicy = ThreadRealtimeContract(period: 100, computation: 20, constraint: 50)
    XCTAssertNotNil(validPolicy)
    XCTAssertTrue(words.withUnsafeMutableBufferPointer {
      ThreadManagementScalarContract.writeArguments(
        .setRealtime(thread: 9, policy: validPolicy!), into: $0)
    })
    XCTAssertEqual(words, [9, 100, 20, 50])

    var short: [UInt64] = [.max]
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      ThreadManagementScalarContract.writeArguments(.setQos(thread: 7, qos: 4), into: $0)
    })
    XCTAssertEqual(short, [.max])

    var exact: [UInt64] = [.max, .max]
    XCTAssertTrue(exact.withUnsafeMutableBufferPointer {
      ThreadManagementScalarContract.writeArguments(.setQos(thread: 7, qos: 4), into: $0)
    })
    XCTAssertEqual(exact, [7, 4])

    var kill: [UInt64] = [.max]
    XCTAssertTrue(kill.withUnsafeMutableBufferPointer {
      ThreadManagementScalarContract.writeArguments(.kill(thread: 33), into: $0)
    })
    XCTAssertEqual(kill, [33])
  }
}
