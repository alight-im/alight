import TarwinPanic
import TarwinPanicInspect
import TarwinTrace
import XCTest

final class PanicInspectTests: XCTestCase {
  let cause = PanicCause.assertion(cpu: 1, pc: 0xffff_8000_0012_3456, site: 77)

  /// The host renderer exposes every canonical kind of evidence from one
  /// committed record, preserving register and payload bytes exactly.
  func testRendererPresentsValidatedEvidence() throws {
    let machine = try Machine(cpuCount: 2)
    XCTAssertEqual(machine.logLine(100), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 0, at: 110), .stored)
    machine.stop(0, .panicking)
    machine.stop(1, .interrupt)
    XCTAssertEqual(machine.write(cause, time: 200), .ramOnly)

    let rendered = try XCTUnwrap(
      renderPanicEvidence(capacity: UInt64(machine.region.count)) { machine.region[Int($0)] })
    XCTAssertTrue(rendered.contains("panic-record bytes="))
    XCTAssertTrue(rendered.contains("cause=TARWIN-P0002"))
    XCTAssertTrue(rendered.contains("cpu 0 status=captured-panicking registers=101112131415161718191a1b1c1d1e1f"))
    XCTAssertTrue(rendered.contains("cpu 0 frame 0=0x1000"))
    XCTAssertTrue(rendered.contains("cpu 1 status=captured-stop-interrupt"))
    XCTAssertTrue(rendered.contains("log time=100 category=boot level=notice"))
    XCTAssertTrue(
      rendered.contains(
        "panic-cause=TARWIN-P0002 reason=assertion cpu=1 panic-time=200 pc=0xffff800000123456 address=0x0 subject=0x4d detail=0x0"))
    XCTAssertTrue(rendered.contains("trace time=110 cpu=0 kind=contextSwitch"))
    XCTAssertTrue(rendered.contains("event=context-switch previous-thread=0x0 next-thread=0x6e"))
  }

  /// Canonical panic causes, diagnostic reports and every kernel-event shape
  /// are decoded through the format owners' parsers while the raw payload and
  /// trace words remain visible in the same lines.
  func testRendererDecodesCanonicalDiagnosticsAndKernelEvents() throws {
    let machine = try Machine(cpuCount: 1)
    for kind in [
      TraceKind.wake, .interrupt, .syscall, .fault, .block, .network, .fence, .power,
    ] {
      XCTAssertTrue(machine.trace.pointee.gate.set(kind, enabled: true))
    }
    let report = TarwinDiagnosticReport.driverRestart(device: 0x44, cause: .dmaFault)
    XCTAssertEqual(machine.log.pointee.report(report, cpu: 0, at: { 100 }), .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .wake, cpu: 0, at: { 110 }, event: { .wakeUp(thread: 7, wakerThread: 3) }), .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .interrupt, cpu: 0, at: { 120 }, event: { .interrupt(number: 0x21, phase: .entry) }),
      .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .syscall, cpu: 0, at: { 130 },
        event: { .systemCall(thread: 8, number: 0x102, phase: .exit, status: 5) }), .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .fault, cpu: 0, at: { 140 },
        event: { .pageFault(thread: 9, address: 0x12345, access: .write, user: true) }), .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .block, cpu: 0, at: { 150 },
        event: { .block(device: 0x20, request: 0x31, operation: .flush, phase: .completion) }),
      .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .network, cpu: 0, at: { 160 },
        event: {
          .network(interface: 0x30, direction: .egress, transportProtocol: 6, byteCount: 0x200)
        }), .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .fence, cpu: 0, at: { 170 }, event: { .fenceSignal(fence: 0x40, status: 0x41) }), .stored)
    XCTAssertEqual(
      machine.trace.pointee.emit(
        .power, cpu: 0, at: { 180 }, event: { .powerState(domain: 0x50, previous: 1, next: 2) }),
      .stored)
    machine.stop(0, .panicking)
    XCTAssertEqual(machine.write(cause, time: 200), .ramOnly)

    let rendered = try XCTUnwrap(
      renderPanicEvidence(capacity: UInt64(machine.region.count)) { machine.region[Int($0)] })
    XCTAssertTrue(rendered.contains("payload=54415257494e2d44"))
    XCTAssertTrue(
      rendered.contains(
        "diagnostic=TARWIN-D0002 subject=0x44 detail=0x3 response=restart-driver driver-restart-cause=dma-fault"))
    XCTAssertTrue(rendered.contains("event=wake-up thread=0x7 waker-thread=0x3"))
    XCTAssertTrue(rendered.contains("event=interrupt number=0x21 phase=entry"))
    XCTAssertTrue(
      rendered.contains("event=system-call thread=0x8 number=0x102 phase=exit status=0x5"))
    XCTAssertTrue(
      rendered.contains("event=page-fault thread=0x9 page=0x12000 access=write user=true"))
    XCTAssertTrue(
      rendered.contains("event=block device=0x20 request=0x31 operation=flush phase=completion"))
    XCTAssertTrue(
      rendered.contains(
        "event=network interface=0x30 direction=egress transport-protocol=0x6 byte-count=0x200"))
    XCTAssertTrue(rendered.contains("event=fence-signal fence=0x40 status=0x41"))
    XCTAssertTrue(rendered.contains("event=power-state domain=0x50 previous=0x1 next=0x2"))
  }

  /// No rendering is produced for bytes the canonical evidence reader
  /// refuses, so the operator never mistakes damaged data for a diagnosis.
  func testRendererRefusesInvalidEvidence() throws {
    let machine = try Machine(cpuCount: 1)
    machine.stop(0, .panicking)
    XCTAssertEqual(machine.write(cause, time: 200), .ramOnly)
    var bytes = machine.region
    bytes[Int(PanicLayout.header)] ^= 1
    XCTAssertNil(renderPanicEvidence(capacity: UInt64(bytes.count)) { bytes[Int($0)] })
  }
}
