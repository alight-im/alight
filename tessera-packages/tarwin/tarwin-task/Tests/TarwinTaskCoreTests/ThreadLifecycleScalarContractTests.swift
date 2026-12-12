import TarwinTaskCore
import XCTest

final class ThreadLifecycleScalarContractTests: XCTestCase {
  private func assess(
    _ operation: String,
    _ words: [UInt64]
  ) -> ThreadLifecycleScalarAssessment {
    words.withUnsafeBufferPointer { buffer in
      switch operation {
      case "current": return ThreadLifecycleScalarContract.assessCurrent(words: buffer)
      case "exit": return ThreadLifecycleScalarContract.assessExit(words: buffer)
      case "id": return ThreadLifecycleScalarContract.assessId(words: buffer)
      default: return ThreadLifecycleScalarContract.assessStart(words: buffer)
      }
    }
  }

  func testCurrentRequiresZeroWords() {
    guard case .valid(let operation) = assess("current", []) else {
      return XCTFail("valid Thread.current input refused")
    }
    XCTAssertEqual(operation, .current)
    for words in [[0], [1, 2]] as [[UInt64]] {
      guard case .refused = assess("current", words) else {
        return XCTFail("Thread.current accepted scalar input \(words)")
      }
    }
  }

  func testExitPreservesEverySignedCodeBitPatternExactly() {
    for word in [UInt64(0), 1, 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, UInt64.max] {
      guard case .valid(let operation) = assess("exit", [word]) else {
        XCTFail("thread exit code bit pattern \(word) refused")
        continue
      }
      XCTAssertEqual(operation, .exit(code: Int64(bitPattern: word)))
    }
    for words in [[], [1, 2]] as [[UInt64]] {
      guard case .refused = assess("exit", words) else {
        return XCTFail("malformed Thread.exit width \(words.count) accepted")
      }
    }
  }

  func testIdAndStartUseExactOpaqueThreadOrder() {
    let cases: [(String, UInt64, ThreadLifecycleScalarOperation)] = [
      ("id", 31, .id(thread: 31)),
      ("start", 32, .start(thread: 32)),
    ]
    for (name, handle, expected) in cases {
      guard case .valid(let operation) = assess(name, [handle]) else {
        XCTFail("\(name) valid scalar input refused")
        continue
      }
      XCTAssertEqual(operation, expected)
      for words in [[], [handle, handle]] as [[UInt64]] {
        guard case .refused = assess(name, words) else {
          XCTFail("\(name) accepted malformed width \(words.count)")
          continue
        }
      }
    }
  }

  func testZeroIsOpaqueHandleEvidenceRatherThanScalarMalformed() {
    for name in ["id", "start"] {
      guard case .valid = assess(name, [0]) else {
        return XCTFail("\(name) zero handle was consumed as scalar malformed input")
      }
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    var empty: [UInt64] = []
    XCTAssertTrue(empty.withUnsafeMutableBufferPointer {
      ThreadLifecycleScalarContract.writeArguments(.current, into: $0)
    })

    var wrongZero: [UInt64] = [.max]
    XCTAssertFalse(wrongZero.withUnsafeMutableBufferPointer {
      ThreadLifecycleScalarContract.writeArguments(.current, into: $0)
    })
    XCTAssertEqual(wrongZero, [.max])

    var one: [UInt64] = [0]
    XCTAssertTrue(one.withUnsafeMutableBufferPointer {
      ThreadLifecycleScalarContract.writeArguments(.exit(code: Int64.min), into: $0)
    })
    XCTAssertEqual(one, [UInt64(bitPattern: Int64.min)])

    let projections: [(ThreadLifecycleScalarOperation, UInt64)] = [
      (ThreadLifecycleScalarOperation.id(thread: 44), UInt64(44)),
      (.start(thread: 45), UInt64(45)),
    ]
    for (operation, expected) in projections {
      one[0] = 0
      XCTAssertTrue(one.withUnsafeMutableBufferPointer {
        ThreadLifecycleScalarContract.writeArguments(operation, into: $0)
      })
      XCTAssertEqual(one, [expected])
    }

    var short: [UInt64] = []
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      ThreadLifecycleScalarContract.writeArguments(.start(thread: 45), into: $0)
    })
  }
}
