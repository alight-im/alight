import Dispatch
import Synchronization
import XCTest
@testable import TarwinObject

private final class Shared: Sendable {
  let header: ObjectHeader
  let destroys = Atomic<Int>(0)
  init() {
    header = ObjectHeader(source: KoidSource(), ownerJob: 1, kind: TarwinKind.port, maximumRights: 7)!
  }
}

final class LifetimeTests: XCTestCase {
  func testKoidExhaustionNeverRecyclesZeroOrOne() {
    let source = KoidSource(after: .max - 1)
    XCTAssertEqual(source.issue(), .max)
    XCTAssertNil(source.issue())
  }

  func testPresenceCeilingIsEnforcedBeforeIssuingIdentity() {
    let ids = KoidSource()
    if let _ = ObjectHeader(source: ids, ownerJob: 8, kind: TarwinKind.presence, maximumRights: 3) {
      XCTFail("Presence cannot be duplicated or transferred")
    }
    XCTAssertEqual(ids.issue(), 1)
  }

  func testFinalReleaseHasOneWinnerAndCannotResurrect() {
    let shared = Shared()
    for _ in 1..<512 { XCTAssertTrue(shared.header.retainIfLive()) }
    DispatchQueue.concurrentPerform(iterations: 512) { _ in
      if shared.header.release() == .destroy {
        shared.destroys.wrappingAdd(1, ordering: .relaxed)
      }
    }
    XCTAssertEqual(shared.destroys.load(ordering: .relaxed), 1)
    XCTAssertFalse(shared.header.retainIfLive())
    XCTAssertEqual(shared.header.release(), .alreadyReleased)
  }

  func testConcurrentSignalWritersDoNotLoseBits() {
    let shared = Shared()
    DispatchQueue.concurrentPerform(iterations: 32) { bit in
      _ = shared.header.updateSignals(clear: 0, set: 1 << bit)
    }
    XCTAssertEqual(shared.header.signals, .max)
    XCTAssertEqual(shared.header.updateSignals(clear: .max, set: 3), 3)
  }

  func testDiagnosticNameReturnsFullLengthAndTruncatesOnlyTheCopy() {
    let shared = Shared()
    let name = (0..<64).map { UInt8($0) }
    name.withUnsafeBytes { shared.header.setDiagnosticName($0) }

    var short = [UInt8](repeating: 0, count: 16)
    let length = short.withUnsafeMutableBytes { shared.header.copyDiagnosticName(into: $0) }
    XCTAssertEqual(length, 64)
    XCTAssertEqual(short, Array(name.prefix(16)))

    var full = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(full.withUnsafeMutableBytes { shared.header.copyDiagnosticName(into: $0) }, 64)
    XCTAssertEqual(full, name)

    let replacement: [UInt8] = [7, 8, 9]
    replacement.withUnsafeBytes { shared.header.setDiagnosticName($0) }
    full = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(full.withUnsafeMutableBytes { shared.header.copyDiagnosticName(into: $0) }, 3)
    XCTAssertEqual(Array(full.prefix(3)), replacement)
  }

  func testConcurrentDiagnosticNameReadersObserveOnlyCompletePublications() {
    let shared = Shared()
    let first = (0..<64).map { UInt8($0) }
    let second = (0..<64).map { UInt8($0 ^ 0xff) }
    let violations = Atomic<Int>(0)

    DispatchQueue.concurrentPerform(iterations: 8) { lane in
      if lane < 2 {
        let publication = lane == 0 ? first : second
        for _ in 0..<256 {
          publication.withUnsafeBytes { shared.header.setDiagnosticName($0) }
        }
      } else {
        for _ in 0..<1024 {
          var bytes = [UInt8](repeating: 0, count: 64)
          let length = bytes.withUnsafeMutableBytes { shared.header.copyDiagnosticName(into: $0) }
          if length != 0 {
            if length != 64 || bytes != first && bytes != second {
              violations.wrappingAdd(1, ordering: .relaxed)
            }
          }
        }
      }
    }
    XCTAssertEqual(violations.load(ordering: .relaxed), 0)
  }
}
