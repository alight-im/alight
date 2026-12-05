import TarwinArchAarch64
import Testing

@Test func permissionOverlayIndexReplacesOnlyLeafBits62Through60() throws {
  let base = UInt64(0x1fff_ffff_ffff_ffff)
  for index in UInt8(0)..<ArmPermissionOverlay.indexCount {
    let leaf = try #require(ArmPermissionOverlay.leaf(base, index: index))
    #expect(ArmPermissionOverlay.index(ofLeaf: leaf) == index)
    #expect(leaf & ~(UInt64(7) << 60) == base & ~(UInt64(7) << 60))
  }
  #expect(ArmPermissionOverlay.leaf(base, index: ArmPermissionOverlay.indexCount) == nil)
}

@Test func permissionOverlayRegisterReplacesExactlyOneIndex() throws {
  var start = UInt64(0)
  for index in 0..<UInt64(ArmPermissionOverlay.indexCount) {
    start |= (index + 1) << (index * 4)
  }
  let changed = try #require(
    ArmPermissionOverlay.permissionRegister(
      start, index: 3, permission: ArmPermissionOverlay.readWritePermission))
  #expect(ArmPermissionOverlay.permission(in: changed, index: 3) == 5)
  for index in 0..<UInt8(8) where index != 3 {
    #expect(
      ArmPermissionOverlay.permission(in: changed, index: index)
        == ArmPermissionOverlay.permission(in: start, index: index))
  }
  #expect(
    ArmPermissionOverlay.permissionRegister(start, index: 8, permission: 1) == nil)
  #expect(
    ArmPermissionOverlay.permissionRegister(start, index: 1, permission: 8) == nil)
}

@Test func permissionOverlayControlAndPermissionEncodingsAreExact() {
  #expect(ArmPermissionOverlay.readWritePermission == 5)
  #expect(ArmPermissionOverlay.unrestrictedPermission == 7)
  #expect(!ArmPermissionOverlay.permissionValid(8))
  let current = UInt64(0x4200)
  let enabled = ArmPermissionOverlay.translationControlEnablingOverlay(current)
  #expect(ArmPermissionOverlay.translationControlHasOverlay(enabled))
  #expect(enabled & ~ArmPermissionOverlay.translationControlEnable == current)
  #expect(!ArmPermissionOverlay.translationControlHasOverlay(current))
  let userEnabled = ArmPermissionOverlay.translationControlEnablingUserOverlay(current)
  #expect(ArmPermissionOverlay.translationControlHasUserOverlay(userEnabled))
  #expect(userEnabled & ~ArmPermissionOverlay.userTranslationControlEnable == current)
  #expect(!ArmPermissionOverlay.translationControlHasUserOverlay(current))
  #expect(ArmPermissionOverlay.userInitialRegister == ArmPermissionOverlay.unrestrictedPermission)
  #expect(ArmPermissionOverlay.permission(in: ArmPermissionOverlay.userInitialRegister, index: 0) == 7)
  #expect(ArmPermissionOverlay.permission(in: ArmPermissionOverlay.userInitialRegister, index: 1) == 0)
}

@Test func kernelInitialOverlayRegisterStartsOrdinaryOpenAndIndicesClosed() {
  #expect(
    ArmPermissionOverlay.permission(in: ArmPermissionOverlay.kernelInitialRegister, index: 0)
      == ArmPermissionOverlay.unrestrictedPermission)
  for index in UInt8(1)..<ArmPermissionOverlay.indexCount {
    #expect(
      ArmPermissionOverlay.permission(in: ArmPermissionOverlay.kernelInitialRegister, index: index)
        == ArmPermissionOverlay.noPermission)
  }
}
