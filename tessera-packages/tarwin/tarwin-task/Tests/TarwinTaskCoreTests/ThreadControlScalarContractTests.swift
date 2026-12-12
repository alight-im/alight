import TarwinTaskCore
import XCTest

final class ThreadControlScalarContractTests: XCTestCase {
  private func assess(
    _ operation: String,
    _ words: [UInt64]
  ) -> ThreadControlScalarAssessment {
    words.withUnsafeBufferPointer { buffer in
      switch operation {
      case "yield": return ThreadControlScalarContract.assessYield(words: buffer)
      case "sleep": return ThreadControlScalarContract.assessSleep(words: buffer)
      case "tlsBase": return ThreadControlScalarContract.assessTlsBase(words: buffer)
      default: return ThreadControlScalarContract.assessSetTlsBase(words: buffer)
      }
    }
  }

  func testZeroWordOperationsRequireEmptyInput() {
    for (name, expected) in [
      ("yield", ThreadControlScalarOperation.yield),
      ("tlsBase", .tlsBase),
    ] {
      guard case .valid(let operation) = assess(name, []) else {
        XCTFail("\(name) empty scalar input refused")
        continue
      }
      XCTAssertEqual(operation, expected)
      guard case .refused = assess(name, [0]) else {
        XCTFail("\(name) accepted a scalar word")
        continue
      }
    }
  }

  func testSleepRequiresExactlyOneOpaqueDeadlineWord() {
    for deadline in [UInt64(0), 123, UInt64.max] {
      guard case .valid(let operation) = assess("sleep", [deadline]) else {
        XCTFail("deadline \(deadline) failed opaque scalar assessment")
        continue
      }
      XCTAssertEqual(operation, .sleep(deadline: deadline))
    }
    for words in [[], [1, 2]] as [[UInt64]] {
      guard case .refused = assess("sleep", words) else {
        return XCTFail("malformed sleep scalar input \(words) accepted")
      }
    }
  }

  func testSetTlsBaseRequiresCanonicalNonzeroControlBlockAlignment() {
    guard case .valid(let operation) = assess("set", [0x5040]) else {
      return XCTFail("aligned replacement control block refused")
    }
    XCTAssertEqual(operation, .setTlsBase(base: 0x5040))

    for base in [UInt64(0), 0x5041, 0x5048, 0x5020] {
      guard case .refused = assess("set", [base]) else {
        XCTFail("malformed replacement control block \(base) accepted")
        continue
      }
    }
    for words in [[], [0x5040, 0x5040]] as [[UInt64]] {
      guard case .refused = assess("set", words) else {
        return XCTFail("malformed replacement scalar width \(words.count) accepted")
      }
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    var empty: [UInt64] = []
    XCTAssertTrue(empty.withUnsafeMutableBufferPointer {
      ThreadControlScalarContract.writeArguments(.yield, into: $0)
    })

    var wrongZero: [UInt64] = [.max]
    XCTAssertFalse(wrongZero.withUnsafeMutableBufferPointer {
      ThreadControlScalarContract.writeArguments(.tlsBase, into: $0)
    })
    XCTAssertEqual(wrongZero, [.max])

    var one: [UInt64] = [.max]
    XCTAssertTrue(one.withUnsafeMutableBufferPointer {
      ThreadControlScalarContract.writeArguments(.sleep(deadline: 99), into: $0)
    })
    XCTAssertEqual(one, [99])

    var short: [UInt64] = []
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      ThreadControlScalarContract.writeArguments(.setTlsBase(base: 0x5040), into: $0)
    })
  }
}
