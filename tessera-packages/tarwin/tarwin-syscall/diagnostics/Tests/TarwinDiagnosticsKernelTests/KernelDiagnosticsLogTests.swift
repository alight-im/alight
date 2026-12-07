import TarwinDiagnosticsKernel
import TarwinSyscall
import TarwinTrace
import XCTest

/// The diagnostics composition's owner of the canonical kernel log ring.
final class KernelDiagnosticsLogTests: XCTestCase {
  private func makeLog(
    capacity: UInt64 = 64
  ) -> (KernelDiagnosticsLog, UnsafeMutableRawBufferPointer) {
    let bytes = KernelDiagnosticsLog.storageBytes(capacity: capacity)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    let log = KernelDiagnosticsLog(
      storage: storage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace))!
    return (log, storage)
  }

  /// A bad-origin dispatch is logged once with the process and instruction
  /// address as evidence, and the logger service reads exactly that report
  /// from the published ring.
  func testBadOriginReachesLoggerAsSystemCallDiagnostic() {
    var (log, storage) = makeLog()
    defer { storage.deallocate() }
    var time: UInt64 = 12_000
    let result = log.reportDispatch(
      .terminateBadOrigin, process: 0x1234, pc: 0x5678, cpu: 0, at: { time })
    XCTAssertEqual(result, .stored)

    var service = KernelLogServiceRing(mapping: log.serviceRingRegion)
    XCTAssertNotNil(service)
    var reports: [TarwinDiagnosticReport] = []
    let stepped = service!.step { entry in
      if let report = entry.diagnosticReport { reports.append(report) }
      return true
    }
    XCTAssertEqual(stepped, .progress)
    XCTAssertEqual(reports, [
      TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 0x1234, detail: 0x5678)!
    ])
  }

  /// Ordinary and successful terminal dispatch results are not diagnostics:
  /// they produce no report and leave the kernel log untouched.
  func testOrdinaryDispatchResultsAreNotDiagnostics() {
    var (log, storage) = makeLog()
    defer { storage.deallocate() }
    XCTAssertNil(
      log.reportDispatch(.returned(CallResult()), process: 1, pc: 2, cpu: 0, at: { 3 }))
    XCTAssertNil(log.reportDispatch(.stopCaller, process: 1, pc: 2, cpu: 0, at: { 3 }))
    var service = KernelLogServiceRing(mapping: log.serviceRingRegion)!
    XCTAssertEqual(service.step { _ in true }, .empty)
  }

  /// Ring publication is only the canonical service region: bytes before it
  /// remain private even though they are part of the same pinned allocation.
  func testOnlyCanonicalRingIsPublished() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    XCTAssertNotNil(KernelLogServiceRing(mapping: log.serviceRingRegion))
    let storageBase = storage.baseAddress!
    let ringBase = log.serviceRingRegion.baseAddress!
    let privatePrefix = UnsafeMutableRawBufferPointer(
      start: storageBase,
      count: Int(bitPattern: ringBase) - Int(bitPattern: storageBase))
    XCTAssertGreaterThan(privatePrefix.count, 0)
    XCTAssertNil(KernelLogServiceRing(mapping: privatePrefix))
  }

  /// Detached logging keeps the newest evidence by consuming the oldest
  /// records itself; after a logger attaches and stops consuming, the ring
  /// again exerts bounded backpressure instead of overwriting unread evidence.
  func testLoggerAttendanceControlsOverwritePolicy() {
    var (log, storage) = makeLog()
    defer { storage.deallocate() }
    var now: UInt64 = 1
    XCTAssertTrue(log.loggerDetached(cpu: 0))
    for _ in 0..<100 {
      XCTAssertEqual(
        log.reportSystemCallOutsideLibTessera(process: 7, pc: now, cpu: 0, at: { now }),
        .stored)
      now += 1
    }
    let detachedTail = KernelLogRingView(mapping: log.serviceRingRegion)!.tail()
    XCTAssertGreaterThan(detachedTail, 0)

    XCTAssertTrue(log.loggerAttached(cpu: 0))
    var outcomes: [KernelLogWriteResult] = []
    for _ in 0..<80 {
      outcomes.append(
        log.reportSystemCallOutsideLibTessera(process: 7, pc: now, cpu: 0, at: { now }))
      now += 1
    }
    XCTAssertTrue(outcomes.contains(.full))
  }
}
