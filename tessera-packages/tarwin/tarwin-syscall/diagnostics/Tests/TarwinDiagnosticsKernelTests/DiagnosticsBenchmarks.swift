import TarwinABI
import TarwinDiagnosticsKernel
import TarwinKernelCalls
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
      var slot = [UInt8](repeating: 0, count: UserTraceRingLayout.slotBytes)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            _ = calls.call(TarwinCall.traceCounter, words)
            _ = slot.withUnsafeMutableBytes { reader.take(ring: 0, into: $0) }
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
}
