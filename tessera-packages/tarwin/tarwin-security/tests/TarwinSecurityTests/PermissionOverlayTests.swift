import XCTest
@testable import TarwinSecurity

final class PermissionOverlayTests: XCTestCase {
  func testOverlayIndexRoundTripsThroughALeafWithoutDisturbingIt() {
    let leaf: UInt64 = 0x1234_5678_9abc_def3
    for index: UInt8 in 1..<ArmStage1PermissionOverlay.indexCount {
      guard let marked = ArmStage1PermissionOverlay.leaf(leaf, index: index) else {
        XCTFail("architectural overlay index refused")
        continue
      }
      XCTAssertEqual(ArmStage1PermissionOverlay.index(ofLeaf: marked), index)
      XCTAssertEqual(marked & ~(UInt64(7) << 60), leaf & ~(UInt64(7) << 60))
    }
    XCTAssertNil(ArmStage1PermissionOverlay.leaf(leaf, index: ArmStage1PermissionOverlay.indexCount))
  }

  func testPermissionRegisterChangesOnlyTheSelectedOverlayEntry() {
    let start: UInt64 = 0x0123_4567_89ab_cdef
    guard
      let opened = ArmStage1PermissionOverlay.permissionRegister(
        start, index: 3, permission: ArmStage1PermissionOverlay.openPermission),
      let closed = ArmStage1PermissionOverlay.permissionRegister(
        opened, index: 3, permission: ArmStage1PermissionOverlay.closedPermission)
    else {
      XCTFail("valid overlay permissions refused")
      return
    }
    XCTAssertEqual(
      ArmStage1PermissionOverlay.permission(in: opened, index: 3),
      ArmStage1PermissionOverlay.openPermission)
    XCTAssertEqual(
      ArmStage1PermissionOverlay.permission(in: closed, index: 3),
      ArmStage1PermissionOverlay.closedPermission)
    for index: UInt8 in 0..<ArmStage1PermissionOverlay.indexCount where index != 3 {
      XCTAssertEqual(
        ArmStage1PermissionOverlay.permission(in: closed, index: index),
        ArmStage1PermissionOverlay.permission(in: start, index: index))
    }
    XCTAssertNil(ArmStage1PermissionOverlay.permissionRegister(start, index: 8, permission: 1))
    XCTAssertNil(ArmStage1PermissionOverlay.permissionRegister(start, index: 1, permission: 8))
  }

  func testOpeningAndClosingAreDistinctOverlayPermissions() {
    XCTAssertNotEqual(
      ArmStage1PermissionOverlay.openPermission,
      ArmStage1PermissionOverlay.closedPermission)
    XCTAssertTrue(ArmStage1PermissionOverlay.permissionValid(ArmStage1PermissionOverlay.openPermission))
    XCTAssertTrue(ArmStage1PermissionOverlay.permissionValid(ArmStage1PermissionOverlay.closedPermission))
  }

  func testEnablingTranslationControlPreservesEveryOtherControl() {
    let current: UInt64 = 0x0000_0000_0000_0012
    let enabled = ArmStage1PermissionOverlay.translationControlEnablingOverlay(current)
    XCTAssertTrue(ArmStage1PermissionOverlay.translationControlHasOverlay(enabled))
    XCTAssertEqual(enabled & ~ArmStage1PermissionOverlay.translationControlEnable, current)
    XCTAssertFalse(ArmStage1PermissionOverlay.translationControlHasOverlay(current & ~ArmStage1PermissionOverlay.translationControlEnable))
  }
}
