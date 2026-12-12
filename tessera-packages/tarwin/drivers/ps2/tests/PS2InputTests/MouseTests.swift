import HIDInput
import XCTest

@testable import PS2Input

/// Packet forms QEMU's mouse does not produce on request.
final class MouseTests: XCTestCase {
  private func values(_ event: PS2DecoderEvent?) throws -> [UInt32: Int64] {
    guard case .report(let bytes)? = event else { return [:] }
    let shape = try HIDReportDescriptor(bytes: PS2MouseFormat.descriptor)
    let report = try HIDReport(bytes, kind: .input, descriptor: shape)
    var values: [UInt32: Int64] = [:]
    report.forEachControl(in: shape) { usage, value, _ in values[usage.rawValue] = Int64(value) }
    return values
  }
  private let x = HIDUsage(page: 1, id: 0x30).rawValue, y = HIDUsage(page: 1, id: 0x31).rawValue
  private let wheel = HIDUsage(page: 1, id: 0x38).rawValue

  func testTheFiveButtonFormCarriesItsExtraButtonsAndAShortWheel() throws {
    var mouse = PS2MouseDecoder(wheel: true, extraButtons: true)
    XCTAssertNil(mouse.accept(0x08))
    XCTAssertNil(mouse.accept(0))
    XCTAssertNil(mouse.accept(0))
    // Fourth button down, wheel one notch towards the user.
    let report = try values(mouse.accept(0x11))
    XCTAssertEqual(report[HIDUsage(page: 9, id: 4).rawValue], 1)
    XCTAssertEqual(report[HIDUsage(page: 9, id: 5).rawValue], 0)
    XCTAssertEqual(report[wheel], -1)
  }

  func testAPlainMouseReportsAfterThreeBytesAndNothingForAnIdlePacket() throws {
    var mouse = PS2MouseDecoder(wheel: false, extraButtons: false)
    XCTAssertNil(mouse.accept(0x18))
    XCTAssertNil(mouse.accept(0xfe))
    let report = try values(mouse.accept(0x03))
    XCTAssertEqual(report[x], -2)
    XCTAssertEqual(report[y], -3)
    for byte in [0x08, 0, 0] as [UInt8] { XCTAssertNil(mouse.accept(byte)) }
  }

  func testReleaseAllReportsHeldButtonsUpOnce() throws {
    var mouse = PS2MouseDecoder(wheel: false, extraButtons: false)
    XCTAssertNil(mouse.accept(0x09))
    XCTAssertNil(mouse.accept(0))
    XCTAssertEqual(try values(mouse.accept(0))[HIDUsage(page: 9, id: 1).rawValue], 1)
    let release = try values(mouse.releaseAll())
    XCTAssertEqual(release[HIDUsage(page: 9, id: 1).rawValue], 0)
    XCTAssertEqual(release[x], 0)
    XCTAssertEqual(release[y], 0)
    XCTAssertNil(mouse.releaseAll())

    var fresh = PS2MouseDecoder(wheel: false, extraButtons: false)
    XCTAssertNil(fresh.releaseAll())
  }

  func testALostByteCostsOnePacketAndAnOverflowIsNoMovement() throws {
    var mouse = PS2MouseDecoder(wheel: false, extraButtons: false)
    // The tail of a packet whose head was lost, then a whole one.
    XCTAssertNil(mouse.accept(0x05))
    XCTAssertNil(mouse.accept(0x09))
    XCTAssertNil(mouse.accept(4))
    XCTAssertEqual(try values(mouse.accept(0))[x], 4)
    // Both counters overflowed while the left button was let go.
    XCTAssertNil(mouse.accept(0xc8))
    XCTAssertNil(mouse.accept(0xff))
    let report = try values(mouse.accept(0xff))
    XCTAssertEqual(report[x], 0)
    XCTAssertEqual(report[y], 0)
    XCTAssertEqual(report[HIDUsage(page: 9, id: 1).rawValue], 0)
    // A mouse plugged in announces itself.
    XCTAssertNil(mouse.accept(0xaa))
    XCTAssertEqual(mouse.accept(0x00), .announced)
  }
}
