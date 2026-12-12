import TarwinABI
import TarwinDiagnosticsKernel
import TarwinSyscall
import TarwinTrace
import XCTest

/// The trace service's validated end of the kernel fallback rings: evidence
/// is stable, malformed input is not consumed and backpressure loses nothing.
final class TraceServiceDrainTests: XCTestCase {
  private func makeEvent(_ host: Host, value: UInt64 = 0) {
    host.record("io")
    if value == 0 {
      host.trace(TarwinCall.traceEnd, "io", process: 3, thread: 4)
    } else {
      host.trace(TarwinCall.traceCounter, "io", name: "queued", tail: [value], process: 3, thread: 4)
    }
  }

  /// A valid slot reaches the service once with the attribution the caller
  /// could not choose, and the tail advances only after acceptance.
  func testValidatedDrainAcceptsAttributedEvidence() {
    let host = Host(cpus: 1)
    makeEvent(host, value: 77)
    let reader = UserTraceReader(mapping: host.space.pointee.traceRegion)!
    var ring = reader.serviceRing(0)!
    var accepted: UserTraceCallRecord?
    XCTAssertEqual(ring.step { record in accepted = record; return true }, .progress)
    XCTAssertEqual(accepted?.process, 3)
    XCTAssertEqual(accepted?.thread, 4)
    XCTAssertEqual(accepted?.header.kind, .counter)
    XCTAssertEqual(accepted?.header.value, 77)
    XCTAssertEqual(ring.tail(), 1)
    XCTAssertEqual(ring.step { _ in true }, .empty)
  }

  /// Sink backpressure is not consumption: the same bytes are offered again
  /// after the service makes room.
  func testBackpressureDoesNotMoveTheSharedTail() {
    let host = Host(cpus: 1)
    makeEvent(host, value: 8)
    let reader = UserTraceReader(mapping: host.space.pointee.traceRegion)!
    var ring = reader.serviceRing(0)!
    var accept = false
    var offers: [UInt64] = []
    XCTAssertEqual(
      ring.step { record in offers.append(record.header.value); return accept }, .backpressure)
    XCTAssertEqual(ring.tail(), 0)
    accept = true
    XCTAssertEqual(
      ring.step { record in offers.append(record.header.value); return accept }, .progress)
    XCTAssertEqual(offers, [8, 8])
    XCTAssertEqual(ring.tail(), 1)
  }

  /// Shared memory is evidence only after validation. A malformed record is
  /// reported in place and is not skipped or consumed silently.
  func testMalformedEvidenceIsNotConsumed() {
    let host = Host(cpus: 1)
    makeEvent(host)
    let firstRecordByte = TarwinDiagnosticsKernel.UserTraceRingLayout.pageBytes + TarwinDiagnosticsKernel.UserTraceRingLayout.slotsOffset
      + TarwinDiagnosticsKernel.UserTraceRingLayout.attributionBytes
    host.space.pointee.traceRegion.storeBytes(of: 99, toByteOffset: firstRecordByte, as: UInt8.self)
    let reader = UserTraceReader(mapping: host.space.pointee.traceRegion)!
    var ring = reader.serviceRing(0)!
    XCTAssertEqual(ring.step { _ in true }, .invalid)
    XCTAssertEqual(ring.tail(), 0)
    XCTAssertEqual(ring.drain.consumed, 0)
  }

  /// A replacement service resumes at the published tail: accepted evidence
  /// is not replayed and evidence published after it remains available.
  func testReplacementServiceResumesAtPublishedTail() {
    let host = Host(cpus: 1)
    host.record("io")
    host.clock = 10
    host.trace(TarwinCall.traceCounter, "io", name: "queued", tail: [1])
    let reader = UserTraceReader(mapping: host.space.pointee.traceRegion)!
    var first = reader.serviceRing(0)!
    XCTAssertEqual(first.step { _ in true }, .progress)

    host.clock = 20
    host.trace(TarwinCall.traceCounter, "io", name: "queued", tail: [2])
    var replacement = reader.serviceRing(0)!
    XCTAssertEqual(replacement.drain.consumed, 1)
    var seen: [(UInt64, UInt64)] = []
    XCTAssertEqual(
      replacement.step { record in
        seen.append((record.header.monotonicNanos, record.header.value))
        return true
      }, .progress)
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.0, 20)
    XCTAssertEqual(seen.first?.1, 2)
    XCTAssertEqual(replacement.step { _ in true }, .empty)
  }

  /// The service sleep sequence closes the publication race: an event that
  /// appears after the first drain and during the waiting announcement is
  /// delivered by the second drain before the service parks.
  func testPrepareForSleepClosesPublicationRace() {
    let host = Host(cpus: 1)
    makeEvent(host, value: 8)
    let reader = UserTraceReader(mapping: host.space.pointee.traceRegion)!
    var ring = reader.serviceRing(0)!
    var announced = false
    var values: [UInt64] = []
    let result = ring.prepareForSleep(
      announce: {
        announced = true
        host.trace(TarwinCall.traceCounter, "io", name: "queued", tail: [9])
      },
      sink: { record in
        values.append(record.header.value)
        return true
      })
    XCTAssertEqual(result, .empty)
    XCTAssertTrue(announced)
    XCTAssertEqual(values, [8, 9])
    XCTAssertEqual(ring.step { _ in true }, .empty)
  }
}
