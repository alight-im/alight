import TarwinABI
import TarwinDiagnosticsKernel
import TarwinSyscall
import TarwinTrace
import XCTest

/// The diagnostics composition's owner of the canonical kernel log ring.
final class KernelDiagnosticsLogTests: XCTestCase {
  private func makeLog(capacity: UInt64 = 64) -> DiagnosticsLogFixture {
    DiagnosticsLogFixture(capacity: capacity)
  }

  /// A bad-origin dispatch is logged once with the process and instruction
  /// address as evidence, and the logger service reads exactly that report
  /// from the published ring.
  func testBadOriginReachesLoggerAsSystemCallDiagnostic() {
    let fixture = makeLog()
    var time: UInt64 = 12_000
    let result = fixture.log.reportDispatch(
      .terminateBadOrigin, process: 0x1234, pc: 0x5678, cpu: 0, at: { time })
    XCTAssertEqual(result, .stored)

    guard var service = KernelLogServiceRing(mapping: fixture.log.serviceRingRegion) else {
      XCTFail("the published ring is valid")
      return
    }
    var reports: [TarwinDiagnosticReport] = []
    let stepped = service.step(sink: { entry in
      if let report = entry.diagnosticReport { reports.append(report) }
      return true
    })
    XCTAssertEqual(stepped, .progress)
    XCTAssertEqual(reports, [
      TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 0x1234, detail: 0x5678)!
    ])
  }

  /// Ordinary and successful terminal dispatch results are not diagnostics:
  /// they produce no report and leave the kernel log untouched.
  func testOrdinaryDispatchResultsAreNotDiagnostics() {
    let fixture = makeLog()
    XCTAssertNil(
      fixture.log.reportDispatch(.returned(CallResult()), process: 1, pc: 2, cpu: 0, at: { 3 }))
    XCTAssertNil(fixture.log.reportDispatch(.stopCaller, process: 1, pc: 2, cpu: 0, at: { 3 }))
    var service = KernelLogServiceRing(mapping: fixture.log.serviceRingRegion)!
    XCTAssertEqual(service.step(sink: { _ in true }), .empty)
  }

  /// Ring publication is only the canonical service region: bytes before it
  /// remain private even though they are part of the same pinned allocation.
  func testOnlyCanonicalRingIsPublished() {
    let fixture = makeLog()
    guard let published = KernelLogServiceRing(mapping: fixture.log.serviceRingRegion) else {
      XCTFail("the published ring is valid")
      return
    }
    XCTAssertGreaterThan(published.view.capacity, 0)
    let storageBase = fixture.storage.baseAddress!
    let ringBase = fixture.log.serviceRingRegion.baseAddress!
    let privatePrefix = UnsafeMutableRawBufferPointer(
      start: storageBase,
      count: Int(bitPattern: ringBase) - Int(bitPattern: storageBase))
    XCTAssertGreaterThan(privatePrefix.count, 0)
    if case .some = KernelLogServiceRing(mapping: privatePrefix) {
      XCTFail("kernel-private producer storage must not validate as the service ring")
    }
  }

  /// Detached logging keeps the newest evidence by consuming the oldest
  /// records itself; after a logger attaches and stops consuming, the ring
  /// again exerts bounded backpressure instead of overwriting unread evidence.
  func testLoggerAttendanceControlsOverwritePolicy() {
    let fixture = makeLog()
    var now: UInt64 = 1
    XCTAssertTrue(fixture.log.loggerDetached(cpu: 0))
    for _ in 0..<100 {
      XCTAssertEqual(
        fixture.log.reportSystemCallOutsideLibTessera(process: 7, pc: now, cpu: 0, at: { now }),
        .stored)
      now += 1
    }
    let detachedTail = KernelLogRingView(mapping: fixture.log.serviceRingRegion)!.tail()
    XCTAssertGreaterThan(detachedTail, 0)

    XCTAssertTrue(fixture.log.loggerAttached(cpu: 0))
    var outcomes: [KernelLogWriteResult] = []
    for _ in 0..<80 {
      outcomes.append(
        fixture.log.reportSystemCallOutsideLibTessera(process: 7, pc: now, cpu: 0, at: { now }))
      now += 1
    }
    XCTAssertTrue(outcomes.contains(.full))
  }
}
