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
    XCTAssertTrue(rendered.contains("trace time=110 cpu=0 kind=contextSwitch"))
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
