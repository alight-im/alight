import TarwinABI
import TarwinDiagnosticsKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import XCTest

/// The diagnostics calls at scale: a write must not cost more as the rings
/// grow or as more has been written through them.
final class DiagnosticsBenchmarks: XCTestCase {
  /// `Log.write` into a ring that has wrapped many times, for a small ring
  /// and one 256 times larger.
  func testLogWriteBesideALargeHistoryBenchmark() {
    var costs: [Double] = []
    for capacity in [32_768, 8 << 20] {
      let host = Host(cpus: 1, logCapacity: capacity)
      let message = [UInt8](repeating: 0x41, count: 200)
      let s = host.place(Array("com.example.app".utf8), at: 0)
      let c = host.place(Array("net".utf8), at: 64)
      let m = host.place(message, at: 128)
      var calls = LogCalls(context: host.context())
      let words: [UInt64] = [3, s, 15, c, 3, m, 200]
      // Fill the ring past its end so every write below drops old records.
      for _ in 0..<(capacity / 256 + 64) { _ = calls.call(TarwinCall.logWrite, words) }
      let rounds = 5_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds { _ = calls.call(TarwinCall.logWrite, words) }
        })
      XCTAssertEqual(host.entries().last?.message, message)
      print("DiagnosticsBenchmarks Log.write, ring of \(capacity) bytes: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// A trace event into a small ring and the largest one, each drained as
  /// the trace service would, after many laps.
  func testTraceEventBesideALargeRingBenchmark() {
    var costs: [Double] = []
    for capacity in [64, 65_536] {
      let host = Host(cpus: 1, traceCapacity: capacity)
      host.record("render")
      let reader = UserTraceReader(mapping: host.space.pointee.traceRegion)!
      let c = host.place(Array("render".utf8), at: 0)
      let n = host.place(Array("frame".utf8), at: 64)
      var calls = TraceCalls(context: host.context())
      let words: [UInt64] = [c, 6, n, 5, 0x1234]
      var service = reader.serviceRing(0)!
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            _ = calls.call(TarwinCall.traceCounter, words)
            XCTAssertEqual(service.drain { _ in true }, .empty)
          }
        })
      XCTAssertEqual(host.lostEvents(), 0)
      print("DiagnosticsBenchmarks Trace.counter, ring of \(capacity) slots: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// `Trace.enabled` with the smallest bitmap and the largest.
  func testTraceEnabledBesideALargeBitmapBenchmark() {
    var costs: [Double] = []
    for bytes in [8, 16_384] {
      let host = Host(cpus: 1, bitmapBytes: bytes)
      host.record("render")
      let c = host.place(Array("render".utf8), at: 0)
      var calls = TraceCalls(context: host.context())
      XCTAssertEqual(calls.call(TarwinCall.traceEnabled, [c, 6]).first, 1)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds { _ = calls.call(TarwinCall.traceEnabled, [c, 6]) }
        })
      print("DiagnosticsBenchmarks Trace.enabled, bitmap of \(bytes) bytes: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// The logger service drain keeps pace beside a small ring and one 256
  /// times larger; validation and copying cost the record, not ring history.
  func testLogServiceDrainBesideALargeHistoryBenchmark() {
    var costs: [Double] = []
    for capacity in [32_768, 8 << 20] {
      let host = Host(cpus: 1, logCapacity: capacity)
      let s = host.place(Array("com.example.app".utf8), at: 0)
      let c = host.place(Array("net".utf8), at: 64)
      let m = host.place([UInt8](repeating: 0x42, count: 200), at: 128)
      var calls = LogCalls(context: host.context())
      let words: [UInt64] = [3, s, 15, c, 3, m, 200]
      let reader = UserLogReader(mapping: host.space.pointee.logRegion)!
      var service = reader.serviceRing(0)!
      let rounds = 8_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            _ = calls.call(TarwinCall.logWrite, words)
            XCTAssertEqual(service.drain { _ in true }, .empty)
          }
        })
      XCTAssertEqual(service.step { _ in true }, .empty)
      print("DiagnosticsBenchmarks validated log drain, ring of \(capacity) bytes: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// System crash recording and validated draining stay bounded by one
  /// report, not by retained history or slot count: a small full detached
  /// ring and one 128 times larger have comparable end-to-end cost.
  func testCrashRecordBesideALargeHistoryBenchmark() {
    final class Machine: KernelCrashReportMachine {
      let crashReports: UnsafePointer<KernelCrashReportSpace>
      init(space: UnsafePointer<KernelCrashReportSpace>) { crashReports = space }
    }

    var costs: [Double] = []
    for slots in [8, 1024] {
      let payloadBytes = 512
      let bytes = KernelCrashReportLayout.regionBytes(slots: slots, payloadBytes: payloadBytes)!
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
      let cursor = UnsafeMutablePointer<KernelCrashReportCursor>.allocate(capacity: 1)
      cursor.initialize(to: KernelCrashReportCursor())
      var space = KernelCrashReportSpace(
        storage: storage, slots: slots, payloadBytes: payloadBytes, cursor: cursor)!
      let registers: [UInt64] = [1, 2]
      let frames: [UInt64] = [0x1000, 0x2000]
      registers.withUnsafeBufferPointer { registerBuffer in
        frames.withUnsafeBufferPointer { frameBuffer in
          let message = ExceptionMessage(
            cause: .permission, threadKoid: 2, processKoid: 1, faultingAddress: 3,
            registers: registerBuffer, backtrace: frameBuffer)!
          let serviceRegion = space.serviceRegion
          withUnsafePointer(to: &space) { spacePointer in
            let machine = Machine(space: spacePointer)
            let identity = KernelCrashIdentity(
              application: 1, team: 0, signingSource: 0, developerMode: false)
            for _ in 0..<(slots * 4) {
              _ = KernelCrashReportRecorder.recordException(
                message, identity: identity, machine: machine)
            }
            let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: payloadBytes, alignment: 16)
            var service = KernelCrashReportService(mapping: serviceRegion, scratch: scratch)!
            let rounds = 10_000
            costs.append(
              perOperation(rounds) {
                for _ in 0..<rounds {
                  _ = KernelCrashReportRecorder.recordException(
                    message, identity: identity, machine: machine)
                  guard service.drain(skip: { _ in }, sink: { _ in true }) == .empty else {
                    XCTFail("published crash report must drain")
                    return
                  }
                }
              })
            scratch.deallocate()
          }
        }
      }
      cursor.deinitialize(count: 1)
      cursor.deallocate()
      storage.deallocate()
      print("DiagnosticsBenchmarks crash record, ring of \(slots) slots: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
