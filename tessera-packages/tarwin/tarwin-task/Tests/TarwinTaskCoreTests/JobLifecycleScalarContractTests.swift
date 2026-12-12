import TarwinTaskCore
import XCTest

final class JobLifecycleScalarContractTests: XCTestCase {
  private func assess(
    _ operation: String,
    _ words: [UInt64]
  ) -> JobLifecycleScalarAssessment {
    words.withUnsafeBufferPointer { buffer in
      switch operation {
      case "kill": return JobLifecycleScalarContract.assessKill(words: buffer)
      case "freeze": return JobLifecycleScalarContract.assessFreeze(words: buffer)
      default: return JobLifecycleScalarContract.assessThaw(words: buffer)
      }
    }
  }

  func testOperationsUseExactOneWordOpaqueJobOrder() {
    let cases: [(String, UInt64, JobLifecycleScalarOperation)] = [
      ("kill", 10, .kill(job: 10)),
      ("freeze", 11, .freeze(job: 11)),
      ("thaw", 12, .thaw(job: 12)),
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
    for name in ["kill", "freeze", "thaw"] {
      guard case .valid = assess(name, [0]) else {
        return XCTFail("\(name) zero handle was consumed as scalar malformed input")
      }
    }
  }

  func testEveryJobWordBitPatternIsPreservedExactly() {
    for word in [UInt64(1), 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, UInt64.max] {
      guard case .valid(let operation) = assess("kill", [word]) else {
        XCTFail("job word \(word) refused")
        continue
      }
      XCTAssertEqual(operation, .kill(job: word))
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    let projections: [(JobLifecycleScalarOperation, UInt64)] = [
      (.kill(job: 20), 20),
      (.freeze(job: 21), 21),
      (.thaw(job: UInt64.max), UInt64.max),
    ]
    for (operation, expected) in projections {
      var one: [UInt64] = [0]
      XCTAssertTrue(one.withUnsafeMutableBufferPointer {
        JobLifecycleScalarContract.writeArguments(operation, into: $0)
      })
      XCTAssertEqual(one, [expected])
    }

    var empty: [UInt64] = []
    XCTAssertFalse(empty.withUnsafeMutableBufferPointer {
      JobLifecycleScalarContract.writeArguments(.kill(job: 20), into: $0)
    })

    var long: [UInt64] = [0xa5, 0xa5]
    XCTAssertFalse(long.withUnsafeMutableBufferPointer {
      JobLifecycleScalarContract.writeArguments(.freeze(job: 21), into: $0)
    })
    XCTAssertEqual(long, [0xa5, 0xa5])
  }
}
