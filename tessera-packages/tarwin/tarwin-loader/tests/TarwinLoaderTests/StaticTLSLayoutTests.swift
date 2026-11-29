import XCTest
@testable import TarwinLoader

final class StaticTLSLayoutTests: XCTestCase {
  func testArchitectureOffsetsAndLateSurplus() throws {
    func template(_ size: UInt64, _ alignment: UInt64) -> ImageTLSTemplate {
      ImageTLSTemplate(fileRange: 0..<0, imageAddress: 0, memoryBytes: size, alignment: alignment)
    }
    for machine in [ElfMachine.aarch64, ElfMachine.rv64] {
      var layout = try XCTUnwrap(StaticTLSLayout(machine: machine, threadPointerAlignment: 64))
      XCTAssertEqual(layout.appendInitial(template(3, 16)), 64)
      XCTAssertEqual(layout.appendInitial(template(5, 32)), 96)
      XCTAssertTrue(layout.reserveSurplus())
      XCTAssertEqual(layout.bytesAboveThreadPointer, 101 + 65536)
      XCTAssertEqual(layout.appendLate(template(32, 64)), 128)
      XCTAssertNil(layout.appendInitial(template(1, 1)))
      XCTAssertNil(layout.appendLate(template(65536, 1)))
      XCTAssertEqual(layout.appendLate(template(1, 1)), 160)
      XCTAssertEqual(layout.bytesBelowThreadPointer, 0)
    }
    var x64 = try XCTUnwrap(StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 64))
    XCTAssertEqual(x64.appendInitial(template(3, 16)), -16)
    XCTAssertEqual(x64.appendInitial(template(4, 8)), -24)
    XCTAssertTrue(x64.reserveSurplus())
    XCTAssertEqual(x64.bytesBelowThreadPointer, 24 + 65536)
    XCTAssertEqual(x64.bytesAboveThreadPointer, 64)
    XCTAssertEqual(x64.appendLate(template(7, 16)), -32)
    XCTAssertNil(x64.appendLate(template(1, 128)))
    XCTAssertNil(x64.appendLate(template(.max, 1)))
    XCTAssertEqual(x64.appendLate(template(1, 1)), -33)
    var exact = try XCTUnwrap(StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 64))
    XCTAssertNil(exact.appendLate(template(1, 1)))
    XCTAssertTrue(exact.reserveSurplus())
    XCTAssertFalse(exact.reserveSurplus())
    XCTAssertEqual(exact.appendLate(template(65536, 64)), -65536)
    XCTAssertNil(exact.appendLate(template(1, 1)))
    XCTAssertNil(StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 32))
  }
}
