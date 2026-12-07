import TarwinPower
import XCTest

final class SystemPowerRegisterTests: XCTestCase {
  func testWholeRegisterWriteDoesNotReadAndUsesExactOffset() {
    let command = SystemPowerRegisterWrite(offset: 0x20, value: 0x5aa5, mask: .max)
    XCTAssertNotNil(command)
    var reads = 0
    var writes: [(UInt64, UInt32)] = []
    let wrote = command?.write(
      at: 0x1000,
      read: { _ in
        reads += 1
        return 0
      },
      write: { address, value in writes.append((address, value)) })
    XCTAssertEqual(wrote, true)
    XCTAssertEqual(reads, 0)
    XCTAssertEqual(writes.map(\.0), [0x1020])
    XCTAssertEqual(writes.map(\.1), [0x5aa5])
  }

  func testMaskedWritePreservesBitsOutsideTheFirmwareMask() {
    let command = SystemPowerRegisterWrite(offset: 4, value: 0x0300, mask: 0x0f00)
    XCTAssertNotNil(command)
    var writes: [UInt32] = []
    let wrote = command?.write(
      at: 0x2000,
      read: { _ in 0xa0f0 },
      write: { _, value in writes.append(value) })
    XCTAssertEqual(wrote, true)
    XCTAssertEqual(writes, [0xa300])
  }

  func testMalformedWriteShapesAreRejectedBeforeAnyRegisterAccess() {
    XCTAssertNil(SystemPowerRegisterWrite(offset: 2, value: 1, mask: 1))
    XCTAssertNil(SystemPowerRegisterWrite(offset: 0, value: 0, mask: 0))
    XCTAssertNil(SystemPowerRegisterWrite(offset: 0, value: 2, mask: 1))
  }

  func testBaseAddressOverflowRefusesBeforeAnyRegisterAccess() {
    let command = SystemPowerRegisterWrite(offset: 4, value: 1, mask: .max)
    XCTAssertNotNil(command)
    var accesses = 0
    let wrote = command?.write(
      at: .max,
      read: { _ in
        accesses += 1
        return 0
      },
      write: { _, _ in accesses += 1 })
    XCTAssertEqual(wrote, false)
    XCTAssertEqual(accesses, 0)
  }
}
