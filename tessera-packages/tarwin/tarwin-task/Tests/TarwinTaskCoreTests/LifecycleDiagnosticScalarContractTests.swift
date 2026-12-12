import TarwinTaskCore
import XCTest

final class LifecycleDiagnosticScalarContractTests: XCTestCase {
  private func assess(
    _ operation: String,
    _ words: [UInt64]
  ) -> LifecycleDiagnosticScalarAssessment {
    words.withUnsafeBufferPointer { buffer in
      switch operation {
      case "reporter": return LifecycleDiagnosticScalarContract.assessSetCrashReporter(words: buffer)
      case "break": return LifecycleDiagnosticScalarContract.assessDebugBreak(words: buffer)
      default: return LifecycleDiagnosticScalarContract.assessDebugIsAttached(words: buffer)
      }
    }
  }

  func testSetCrashReporterRequiresExactlyOneOpaqueChannelWord() {
    for channel in [UInt64(0), 7, UInt64.max] {
      guard case .valid(let operation) = assess("reporter", [channel]) else {
        XCTFail("channel \(channel) was consumed as scalar malformed input")
        continue
      }
      XCTAssertEqual(operation, .setCrashReporter(channel: channel))
    }
    for words in [[], [1, 2]] as [[UInt64]] {
      guard case .refused = assess("reporter", words) else {
        return XCTFail("malformed Crash.setReporter width \(words.count) accepted")
      }
    }
  }

  func testDebugOperationsRequireZeroWords() {
    for (name, expected) in [
      ("break", LifecycleDiagnosticScalarOperation.debugBreak),
      ("attached", .debugIsAttached),
    ] {
      guard case .valid(let operation) = assess(name, []) else {
        XCTFail("\(name) valid empty input refused")
        continue
      }
      XCTAssertEqual(operation, expected)
      guard case .refused = assess(name, [0]) else {
        XCTFail("\(name) accepted a scalar word")
        continue
      }
    }
  }

  func testArgumentProjectionIsExactAndAtomicByWidth() {
    var one: [UInt64] = [0]
    XCTAssertTrue(one.withUnsafeMutableBufferPointer {
      LifecycleDiagnosticScalarContract.writeArguments(.setCrashReporter(channel: 77), into: $0)
    })
    XCTAssertEqual(one, [77])

    var short: [UInt64] = []
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      LifecycleDiagnosticScalarContract.writeArguments(.setCrashReporter(channel: 77), into: $0)
    })

    var empty: [UInt64] = []
    for operation in [
      LifecycleDiagnosticScalarOperation.debugBreak,
      .debugIsAttached,
    ] {
      XCTAssertTrue(empty.withUnsafeMutableBufferPointer {
        LifecycleDiagnosticScalarContract.writeArguments(operation, into: $0)
      })
    }

    var wrongZero: [UInt64] = [.max]
    XCTAssertFalse(wrongZero.withUnsafeMutableBufferPointer {
      LifecycleDiagnosticScalarContract.writeArguments(.debugIsAttached, into: $0)
    })
    XCTAssertEqual(wrongZero, [.max])
  }
}
