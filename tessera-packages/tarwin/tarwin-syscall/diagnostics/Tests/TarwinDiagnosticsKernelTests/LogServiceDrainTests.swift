import TarwinDiagnosticsKernel
import XCTest

/// The logger service's validated end of user-log rings: evidence is stable,
/// malformed input is not consumed and backpressure loses nothing.
final class LogServiceDrainTests: XCTestCase {
  /// A valid record reaches the logger once with the fields the kernel
  /// stamped, as a copy independent of the shared ring.
  func testValidatedDrainAcceptsStableAttributedEvidence() {
    let host = Host()
    host.clock = 91
    host.log(4, "subsystem", "category", Array("message".utf8), process: 31, thread: 44)
    let reader = UserLogReader(mapping: host.space.pointee.logRegion)!
    var ring = reader.serviceRing(0)!
    var accepted: UserLogServiceRecord?
    XCTAssertEqual(ring.step { record in accepted = record; return true }, .progress)
    XCTAssertEqual(accepted?.record.level, 4)
    XCTAssertEqual(accepted?.record.monotonicNanos, 91)
    XCTAssertEqual(accepted?.record.process, 31)
    XCTAssertEqual(accepted?.record.thread, 44)
    if let accepted {
      XCTAssertEqual(
        accepted.record.subsystem.map { accepted.byte($0) }, Array("subsystem".utf8))
      XCTAssertEqual(accepted.record.category.map { accepted.byte($0) }, Array("category".utf8))
      XCTAssertEqual(accepted.record.message.map { accepted.byte($0) }, Array("message".utf8))
    }
    XCTAssertEqual(ring.step { _ in true }, .empty)
  }

  /// Sink backpressure is not consumption: the same copied evidence is
  /// offered again after the logger makes room.
  func testBackpressureDoesNotMoveTheDrainCursor() {
    let host = Host()
    host.log(2, "s", "c", [7])
    let reader = UserLogReader(mapping: host.space.pointee.logRegion)!
    var ring = reader.serviceRing(0)!
    var accept = false
    var offers: [[UInt8]] = []
    XCTAssertEqual(
      ring.step { record in
        offers.append(record.record.message.map { record.byte($0) })
        return accept
      }, .backpressure)
    let refused = ring.position
    accept = true
    XCTAssertEqual(
      ring.step { record in
        offers.append(record.record.message.map { record.byte($0) })
        return accept
      }, .progress)
    XCTAssertEqual(offers, [[7], [7]])
    XCTAssertGreaterThan(ring.position, refused)
  }

  /// Shared memory is evidence only after validation. A malformed record is
  /// reported in place and is neither skipped nor consumed silently.
  func testMalformedEvidenceIsNotConsumed() {
    let host = Host()
    host.log(3, "s", "c", [1])
    let firstRecord = UserLogLayout.pageBytes + UserLogLayout.recordsOffset
    host.space.pointee.logRegion.storeBytes(of: UInt8(99), toByteOffset: firstRecord + 4, as: UInt8.self)
    let reader = UserLogReader(mapping: host.space.pointee.logRegion)!
    var ring = reader.serviceRing(0)!
    XCTAssertEqual(ring.step { _ in true }, .invalid)
    XCTAssertEqual(ring.position, 0)
  }

  /// A service that fell behind resumes at the oldest whole record and the
  /// sequence gap remains the exact measure of what the lossy ring dropped.
  func testOverrunCursorResumesAtOldestWholeRecord() {
    let host = Host()
    host.log(3, "s", "c", [1])
    for _ in 0..<40 { host.log(3, "s", "c", [UInt8](repeating: 2, count: 4000)) }
    let reader = UserLogReader(mapping: host.space.pointee.logRegion)!
    var ring = reader.serviceRing(0)!
    var sequence: UInt64?
    XCTAssertEqual(ring.step { record in sequence = record.record.sequence; return true }, .progress)
    XCTAssertGreaterThan(sequence ?? 0, 0)
    XCTAssertGreaterThanOrEqual(ring.position, ring.oldest())
  }

  /// The service sleep sequence closes the publication race: a record that
  /// appears after the first drain and during the waiting announcement is
  /// delivered by the second drain before the service parks.
  func testPrepareForSleepClosesPublicationRace() {
    let host = Host(cpus: 1)
    host.log(2, "s", "c", [1])
    let reader = UserLogReader(mapping: host.space.pointee.logRegion)!
    var ring = reader.serviceRing(0)!
    var announced = false
    var messages: [[UInt8]] = []
    let result = ring.prepareForSleep(
      announce: {
        announced = true
        host.log(2, "s", "c", [2])
      },
      sink: { record in
        messages.append(record.record.message.map { record.byte($0) })
        return true
      })
    XCTAssertEqual(result, .empty)
    XCTAssertTrue(announced)
    XCTAssertEqual(messages, [[1], [2]])
    XCTAssertEqual(ring.step { _ in true }, .empty)
  }
}
