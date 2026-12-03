import TarwinArchAarch64
import Testing

@Test func ttbr0ASIDConstructionIsArchitecturallyExactAndFailClosed() {
  let root: UInt64 = 0x0000_0000_1000_0000
  #expect(armASIDWidthValid(8))
  #expect(armASIDWidthValid(16))
  #expect(!armASIDWidthValid(0))
  #expect(!armASIDWidthValid(15))
  #expect(armASIDValid(0, bits: 8))
  #expect(armASIDValid(255, bits: 8))
  #expect(!armASIDValid(256, bits: 8))
  #expect(armASIDValid(65535, bits: 16))
  #expect(armUserRootTTBR0Value(physicalRoot: root, asid: 0, asidBits: 8) == root)
  #expect(armUserRootTTBR0Value(physicalRoot: root, asid: 0x123, asidBits: 16) == root | UInt64(0x123) << 48)
  #expect(armUserRootTTBR0Value(physicalRoot: root, asid: 0x123, asidBits: 8) == nil)
  #expect(armUserRootTTBR0Value(physicalRoot: root + 8192, asid: 1, asidBits: 8) == nil)
  #expect(armUserRootTTBR0Value(physicalRoot: 0, asid: 1, asidBits: 8) == nil)
  #expect(armUserRootTTBR0Value(physicalRoot: UInt64(1) << 48, asid: 1, asidBits: 8) == nil)
}

@Test func asidCapacityFollowsTheMachineWidth() {
  #expect(armASIDCapacity(bits: 8) == 256)
  #expect(armASIDCapacity(bits: 16) == 65536)
  #expect(armASIDCapacity(bits: 12) == nil)
}
