import TarwinTaskCore
import XCTest

final class ProcessLifecycleScalarContractTests: XCTestCase {
  private func assess(
    _ operation: String,
    _ words: [UInt64]
  ) -> ProcessLifecycleScalarAssessment {
    words.withUnsafeBufferPointer { buffer in
      switch operation {
      case "current": return ProcessLifecycleScalarContract.assessCurrent(words: buffer)
      case "exit": return ProcessLifecycleScalarContract.assessExit(words: buffer)
      case "kill": return ProcessLifecycleScalarContract.assessKill(words: buffer)
      case "suspend": return ProcessLifecycleScalarContract.assessSuspend(words: buffer)
      case "resume": return ProcessLifecycleScalarContract.assessResume(words: buffer)
      default: return ProcessLifecycleScalarContract.assessStart(words: buffer)
      }
    }
  }

  func testCurrentRequiresZeroWords() {
    guard case .valid(let operation) = assess("current", []) else {
      return XCTFail("valid Process.current input refused")
    }
    XCTAssertEqual(operation, .current)
    for words in [[0], [1, 2]] as [[UInt64]] {
      guard case .refused = assess("current", words) else {
        return XCTFail("Process.current accepted scalar input \(words)")
      }
    }
  }

  func testExitPreservesEverySignedCodeBitPatternExactly() {
    for word in [UInt64(0), 1, 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, UInt64.max] {
      guard case .valid(let operation) = assess("exit", [word]) else {
        XCTFail("exit code bit pattern \(word) refused")
        continue
      }
      XCTAssertEqual(operation, .exit(code: Int64(bitPattern: word)))
    }
    for words in [[], [1, 2]] as [[UInt64]] {
      guard case .refused = assess("exit", words) else {
        return XCTFail("malformed Process.exit width \(words.count) accepted")
      }
    }
  }

  func testControlAndStartOperationsUseExactOpaqueProcessOrder() {
    let cases: [(String, UInt64, ProcessLifecycleScalarOperation)] = [
      ("kill", 10, .kill(process: 10)),
      ("suspend", 11, .suspend(process: 11)),
      ("resume", 12, .resume(process: 12)),
      ("start", 13, .start(process: 13)),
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
    for name in ["kill", "suspend", "resume", "start"] {
      guard case .valid = assess(name, [0]) else {
        return XCTFail("\(name) zero handle was consumed as scalar malformed input")
      }
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    var empty: [UInt64] = []
    XCTAssertTrue(empty.withUnsafeMutableBufferPointer {
      ProcessLifecycleScalarContract.writeArguments(.current, into: $0)
    })

    var wrongZero: [UInt64] = [.max]
    XCTAssertFalse(wrongZero.withUnsafeMutableBufferPointer {
      ProcessLifecycleScalarContract.writeArguments(.current, into: $0)
    })
    XCTAssertEqual(wrongZero, [.max])

    var one: [UInt64] = [0]
    XCTAssertTrue(one.withUnsafeMutableBufferPointer {
      ProcessLifecycleScalarContract.writeArguments(.exit(code: -2), into: $0)
    })
    XCTAssertEqual(one, [UInt64(bitPattern: Int64(-2))])

    let projections: [(ProcessLifecycleScalarOperation, UInt64)] = [
      (ProcessLifecycleScalarOperation.kill(process: 20), UInt64(20)),
      (.suspend(process: 21), UInt64(21)), (.resume(process: 22), UInt64(22)),
      (.start(process: 23), UInt64(23)),
    ]
    for (operation, expected) in projections {
      one[0] = 0
      XCTAssertTrue(one.withUnsafeMutableBufferPointer {
        ProcessLifecycleScalarContract.writeArguments(operation, into: $0)
      })
      XCTAssertEqual(one, [expected])
    }

    var short: [UInt64] = []
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      ProcessLifecycleScalarContract.writeArguments(.kill(process: 20), into: $0)
    })
  }
}
