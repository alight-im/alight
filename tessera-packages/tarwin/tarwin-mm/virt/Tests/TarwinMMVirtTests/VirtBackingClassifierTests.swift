import TarwinMM
import TarwinMMVirt
import XCTest

final class VirtBackingClassifierTests: XCTestCase {
  func testResidentFileBackingKeepsItsSharedOrPrivateOwnershipShape() {
    XCTAssertEqual(
      virtBackingKind(shape: .fileShared, faultBacking: .resident), .fileShared)
    XCTAssertEqual(
      virtBackingKind(shape: .filePrivate, faultBacking: .resident), .filePrivate)
    XCTAssertEqual(
      virtBackingKind(shape: .anonymous, faultBacking: .resident), .resident)
    XCTAssertEqual(
      virtBackingKind(shape: .physical, faultBacking: .resident), .physical)
    XCTAssertEqual(
      virtBackingKind(shape: .contiguous, faultBacking: .resident), .contiguous)
    XCTAssertEqual(
      virtBackingKind(shape: .code, faultBacking: .resident), .code)
  }

  func testFileHoleIsIllegalForBackingThatCannotComeFromTheFileCache() {
    XCTAssertEqual(virtBackingKind(shape: .fileShared, faultBacking: .file), .fileShared)
    XCTAssertEqual(virtBackingKind(shape: .filePrivate, faultBacking: .file), .filePrivate)
    for shape in [VirtObjectBackingShape.anonymous, .physical, .contiguous, .code] {
      XCTAssertNil(virtBackingKind(shape: shape, faultBacking: .file))
    }
  }

  func testObjectKindAndPrivateMappingDetermineBackingShape() {
    XCTAssertEqual(virtObjectBackingShape(.anonymous, privateMapping: false), .anonymous)
    XCTAssertEqual(virtObjectBackingShape(.clone, privateMapping: false), .anonymous)
    XCTAssertEqual(virtObjectBackingShape(.file, privateMapping: false), .fileShared)
    XCTAssertEqual(virtObjectBackingShape(.file, privateMapping: true), .filePrivate)
    XCTAssertEqual(virtObjectBackingShape(.physical, privateMapping: false), .physical)
    XCTAssertEqual(virtObjectBackingShape(.contiguous, privateMapping: false), .contiguous)
    XCTAssertEqual(virtObjectBackingShape(.code, privateMapping: false), .code)
    XCTAssertNil(virtObjectBackingShape(.empty, privateMapping: false))
  }

  func testGeometryAcceptsOnlyTheArchitectureUserRangeAndPageSize() {
    guard let x64 = VirtAddressSpaceGeometry(architecture: .x64, userBits: 47),
      let arm = VirtAddressSpaceGeometry(architecture: .aarch64, userBits: 47)
    else { return XCTFail("valid geometries refused") }
    XCTAssertEqual(x64.pageSize, 4096)
    XCTAssertEqual(arm.pageSize, 16384)
    XCTAssertTrue(x64.containsUser(address: (UInt64(1) << 47) - 1))
    XCTAssertFalse(x64.containsUser(address: UInt64(1) << 47))
    XCTAssertTrue(x64.containsUserRange(base: (UInt64(1) << 47) - 4096, length: 4096))
    XCTAssertFalse(x64.containsUserRange(base: (UInt64(1) << 47) - 2048, length: 4096))
    XCTAssertNil(VirtAddressSpaceGeometry(architecture: .aarch64, userBits: 56))
  }
}
