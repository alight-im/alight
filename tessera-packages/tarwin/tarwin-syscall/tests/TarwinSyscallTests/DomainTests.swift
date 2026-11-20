import XCTest

@testable import TarwinSyscall

final class TarwinSyscallTests: XCTestCase {
  func testOnlyAssignedNumbersCanDispatch() {
    XCTAssertFalse(TarwinCall.isAssigned(0))
    XCTAssertFalse(TarwinCall.isAssigned(.max))
    for assigned in [
      TarwinCall.authorizationRequest, TarwinCall.watchRead,
      TarwinCall.jobFreeze, TarwinCall.virtualMachineUnmap,
      TarwinCall.deviceSlotAllocateVectors, TarwinCall.mmioRangeMap,
    ] {
      XCTAssertTrue(TarwinCall.isAssigned(assigned))
    }
    XCTAssertFalse(TarwinCall.isAssigned(TarwinCall.watchRead + 1))
    XCTAssertFalse(TarwinCall.isAssigned(TarwinCall.jobFreeze - 1))
    XCTAssertFalse(TarwinCall.isAssigned(TarwinCall.deviceSlotAllocateVectors - 1))
    XCTAssertFalse(TarwinCall.isAssigned(TarwinCall.mmioRangeMap + 1))
  }
  func testDomainContracts() {
    XCTAssertTrue(syscallOriginAllowed(124, 4, 100, 128))
    XCTAssertFalse(syscallOriginAllowed(126, 4, 100, 128))
    XCTAssertFalse(syscallOriginAllowed(98, 2, 100, 128))
    XCTAssertEqual(syscallTailBytes(6, 6), 0)
    XCTAssertEqual(syscallTailBytes(7, 6), 16)
    XCTAssertEqual(syscallTailBytes(9, 8), 16)
    XCTAssertEqual(syscallTailBytes(9, 7), 24)
    XCTAssertTrue(syscallTailInRange(112, 16, 100, 128))
    XCTAssertFalse(syscallTailInRange(113, 8, 100, 128))
    XCTAssertFalse(syscallTailInRange(120, 16, 100, 128))
    XCTAssertEqual(syscallStatus(0, 9), 0)
    XCTAssertEqual(syscallStatus(4, 1), 0x1_0000_0004)
  }
  func testUserBufferRangeIsByteGranular() {
    XCTAssertTrue(userBufferInRange(0x1001, 3, 0x1000, 0x2000))
    XCTAssertTrue(userBufferInRange(0, 0, 0x1000, 0x2000))
    XCTAssertFalse(userBufferInRange(0x1001, 0x1000, 0x1000, 0x2000))
    XCTAssertFalse(userBufferInRange(0xfff, 1, 0x1000, 0x2000))
    XCTAssertFalse(userBufferInRange(0x2000, 1, 0x1000, 0x2000))
  }

}
