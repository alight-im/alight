import NetworkInterface
import XCTest

final class AddressTests: XCTestCase {
  func testAddressPacksExactlySixNetworkOrderBytes() {
    let address = NetworkHardwareAddress(0x02, 0xaa, 0xbb, 0xcc, 0xdd, 0xee)
    XCTAssertEqual(address.bytes, [0x02, 0xaa, 0xbb, 0xcc, 0xdd, 0xee])
    XCTAssertEqual(NetworkHardwareAddress(rawValue: address.rawValue), address)
    XCTAssertEqual(address.description, "02:aa:bb:cc:dd:ee")
  }

  func testAddressRefusesAWrongLengthOrWideRawValue() {
    XCTAssertNil(NetworkHardwareAddress(bytes: []))
    XCTAssertNil(NetworkHardwareAddress(bytes: [1, 2, 3, 4, 5]))
    XCTAssertNil(NetworkHardwareAddress(bytes: [1, 2, 3, 4, 5, 6, 7]))
    XCTAssertNil(NetworkHardwareAddress(rawValue: 1 << 48))
  }

  func testStationGroupAndBroadcastClassificationIsExact() {
    XCTAssertTrue(NetworkHardwareAddress(2, 0, 0, 0, 0, 1).isStation)
    XCTAssertFalse(NetworkHardwareAddress(0, 0, 0, 0, 0, 0).isStation)
    XCTAssertFalse(NetworkHardwareAddress(1, 0, 0, 0, 0, 1).isStation)
    XCTAssertTrue(NetworkHardwareAddress(1, 0, 0, 0, 0, 1).isGroup)
    XCTAssertTrue(NetworkHardwareAddress.broadcast.isBroadcast)
    XCTAssertTrue(NetworkHardwareAddress.broadcast.isGroup)
  }
}
