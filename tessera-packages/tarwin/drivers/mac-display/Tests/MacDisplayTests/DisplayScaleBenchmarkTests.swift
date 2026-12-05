import Foundation
import HostedMetalGPU
@testable import MacDisplay
import IOSurface
import Metal
import XPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The scanout boundary carries one presentation lifecycle per frame per
/// output at display rate for the whole uptime of the machine: mode and
/// timing publications, frame validation, in-flight presentation tracking and
/// XPC wire encoding. Every one of those operations must cost the same after
/// arbitrary frame history — a scan, allocation or compaction that grows with
/// the number of frames already carried would eventually miss scanout
/// deadlines. These benchmarks reject that growth.
final class DisplayScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func assertConstantCost(
    _ label: String, iterations: Int, batch: Int, operation: () -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    var batchTimes: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      operation()
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    // Drop the first warm-up batch, then compare the least noisy batch in each
    // half. Positive interference from the shared host must not become a false
    // scale failure; a genuine history-dependent scan raises both minima.
    let half = batchTimes.count / 2
    guard batchTimes.count > 2, let first = batchTimes[1..<half].min(),
      let second = batchTimes[half...].min()
    else {
      XCTFail("not enough batches for \(label)", file: file, line: line)
      return
    }
    let perOperation = Double(second) / Double(batch)
    print("\(label): \(perOperation) ns per operation")
    print("\(label) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(label) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations",
      file: file, line: line)
    XCTAssertLessThan(perOperation, 200_000, file: file, line: line)
  }

  @MainActor
  private final class CountingTransport: MacDisplayTransport {
    var modes = 0
    var removals = 0
    var presentations = 0

    func modeChanged(_ mode: HostedOutputMode) { modes += 1 }
    func outputRemoved(_ output: UInt64, generation: UInt64) { removals += 1 }
    func timing(_ update: MacDisplayTiming) {}
    func presentationFinished(_ result: HostedPresentation) { presentations += 1 }
  }

  @MainActor
  private final class Events: PresentationEventSource {
    private var receive: (@MainActor (PresentationEvent) -> Void)?

    func observe(_ receive: @escaping @MainActor (PresentationEvent) -> Void) {
      self.receive = receive
    }

    func send(_ event: PresentationEvent) { receive?(event) }
  }

  /// The presentation tracker runs its two-event lifecycle once per displayed
  /// frame: begin, completion edge, drawable edge, report. At 120 Hz a week of
  /// uptime is tens of millions of frames; the per-frame cost must not depend
  /// on how many frames already completed.
  @MainActor
  func testPresentationLifecycleCostDoesNotGrowAtScale() {
    var acknowledgments = 0
    let tracker = PresentationTracker { _ in acknowledgments += 1 }
    tracker.setGeneration(1)
    var serial: UInt64 = 0
    assertConstantCost("display presentation lifecycle", iterations: 100_000, batch: 5_000) {
      serial &+= 1
      let frame = HostedFrameID(output: 1, generation: 1, serial: serial)
      let events = Events()
      tracker.begin(frame, events: events)
      events.send(.blitCompleted(success: true))
      events.send(.drawablePresented(time: 42))
    }
    XCTAssertEqual(acknowledgments, 100_000)
  }

  /// A generation change discards the in-flight frame exactly once. Repeating
  /// invalidation across long frame history must stay fixed-cost.
  @MainActor
  func testPresentationDiscardCostDoesNotGrowAtScale() {
    var acknowledgments = 0
    let tracker = PresentationTracker { _ in acknowledgments += 1 }
    var generation: UInt64 = 0
    assertConstantCost("display generation discard", iterations: 100_000, batch: 5_000) {
      generation &+= 1
      tracker.setGeneration(generation)
      let frame = HostedFrameID(output: 1, generation: generation, serial: 1)
      let events = Events()
      tracker.begin(frame, events: events)
      tracker.setGeneration(generation &+ 1)
      events.send(.blitCompleted(success: true))
      events.send(.drawablePresented(time: 42))
    }
    XCTAssertEqual(acknowledgments, 100_000)
  }

  /// The XPC wire encodes and decodes every mode, timing and presentation
  /// message crossing the scanout boundary. Encoding is fixed-width work with
  /// no history at all.
  func testXPCWireCodecCostDoesNotGrowAtScale() throws {
    let mode = try XCTUnwrap(
      HostedOutputMode(output: 3, generation: 4, width: 1920, height: 1080, scale: 2, refreshHz: 60))
    let frame = HostedFrameID(output: 3, generation: 4, serial: 9)
    assertConstantCost("display xpc wire codec", iterations: 100_000, batch: 5_000) {
      let modeMessage = MacDisplayXPCWire.modeMessage(mode)
      guard case .mode? = MacDisplayXPCWire.decode(modeMessage) else {
        XCTFail("mode message did not decode")
        return
      }
      let timing = MacDisplayTiming(output: 3, generation: 4, deadline: 100, targetPresentation: 120)
      guard let timingMessage = MacDisplayXPCWire.timingMessage(timing),
        case .timing? = MacDisplayXPCWire.decode(timingMessage)
      else {
        XCTFail("timing message did not decode")
        return
      }
      guard let presentationMessage = MacDisplayXPCWire.presentationMessage(.presented(frame, time: 1)),
        case .presentation? = MacDisplayXPCWire.decode(presentationMessage)
      else {
        XCTFail("presentation message did not decode")
        return
      }
    }
  }

  /// Malformed messages are dropped before touching output or GPU state; the
  /// rejection walk itself must stay fixed-cost after arbitrary valid traffic.
  func testXPCWireRejectionCostDoesNotGrowAtScale() throws {
    let mode = try XCTUnwrap(
      HostedOutputMode(output: 3, generation: 4, width: 640, height: 480, scale: 1, refreshHz: 60))
    let valid = MacDisplayXPCWire.modeMessage(mode)
    let malformed = MacDisplayXPCWire.modeMessage(mode)
    xpc_dictionary_set_uint64(malformed, "tw.display.width", 0)
    xpc_dictionary_set_string(malformed, "tw.display.height", "not-a-height")
    assertConstantCost("display xpc wire rejection", iterations: 100_000, batch: 5_000) {
      guard case .mode? = MacDisplayXPCWire.decode(valid) else {
        XCTFail("valid mode message did not decode")
        return
      }
      XCTAssertNil(MacDisplayXPCWire.decode(malformed))
    }
  }

  /// Frame validation is the scanout hot path: every offered frame is checked
  /// against the live mode generation before a drawable is involved. A stale
  /// or replayed frame must be rejected at the same cost after arbitrary frame
  /// history, and each rejection must report exactly one discard.
  @MainActor
  func testFrameRejectionCostDoesNotGrowAtScale() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let transport = CountingTransport()
    let output = try XCTUnwrap(MacDisplayOutput(id: 21, device: device, transport: transport))
    defer { output.stop() }
    XCTAssertTrue(output.updateMode(width: 64, height: 64, scale: 1, refreshHz: 60))
    let generation = try XCTUnwrap(output.mode?.generation)
    let surface = try XCTUnwrap(IOSurface(properties: [
      .width: 64, .height: 64, .bytesPerElement: 4, .pixelFormat: 0x42475241,
    ]))
    var serial: UInt64 = 0
    let presentationsBefore = transport.presentations
    assertConstantCost("display stale frame rejection", iterations: 100_000, batch: 5_000) {
      serial &+= 1
      // One generation behind the live mode: replayed scanout evidence that
      // must never reach a drawable.
      let frame = HostedOutputFrame(
        id: HostedFrameID(output: 21, generation: generation &- 1, serial: serial),
        surface: surface)
      XCTAssertFalse(output.receive(frame))
    }
    XCTAssertEqual(transport.presentations - presentationsBefore, 100_000)
  }

  /// Mode publication with unchanged geometry is the common display-link
  /// refresh case: an early exact-match exit that must never walk frame or
  /// generation history.
  @MainActor
  func testUnchangedModeRefreshCostDoesNotGrowAtScale() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let transport = CountingTransport()
    let output = try XCTUnwrap(MacDisplayOutput(id: 22, device: device, transport: transport))
    defer { output.stop() }
    XCTAssertTrue(output.updateMode(width: 64, height: 64, scale: 1, refreshHz: 60))
    let modesBefore = transport.modes
    assertConstantCost("display unchanged mode refresh", iterations: 100_000, batch: 5_000) {
      XCTAssertTrue(output.updateMode(width: 64, height: 64, scale: 1, refreshHz: 60))
    }
    XCTAssertEqual(transport.modes, modesBefore)
  }
}
