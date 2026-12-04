import Testing
import TarwinArchAarch64

@Test func instructionCacheRangeRefusesEmptyAndOverflowingRanges() {
  #expect(ArmInstructionCacheRange(base: 0x1000, byteCount: 0) == nil)
  #expect(ArmInstructionCacheRange(base: UInt64.max, byteCount: 1) != nil)
  #expect(ArmInstructionCacheRange(base: UInt64.max, byteCount: 2) == nil)
  #expect(!armInstructionCacheRangeValid(base: 0x1000, byteCount: 0))
  #expect(!armInstructionCacheRangeValid(base: UInt64.max, byteCount: 2))
  #expect(armInstructionCacheRangeValid(base: 0x1000, byteCount: 4))
}

@Test func instructionCacheMaintenanceCountsEveryTouchedLine() {
  // A range need not begin on a line boundary. One byte in one line is one
  // operation, while bytes crossing a line boundary touch both lines.
  let oneLine = ArmInstructionCacheRange(base: 0x103f, byteCount: 1)
  let crossing = ArmInstructionCacheRange(base: 0x103f, byteCount: 2)
  let exactLine = ArmInstructionCacheRange(base: 0x1040, byteCount: 64)
  let unalignedLineBytes = ArmInstructionCacheRange(base: 0x1041, byteCount: 64)
  #expect(oneLine?.maintenanceLineCount(stride: 64) == 1)
  #expect(crossing?.maintenanceLineCount(stride: 64) == 2)
  #expect(exactLine?.maintenanceLineCount(stride: 64) == 1)
  #expect(unalignedLineBytes?.maintenanceLineCount(stride: 64) == 2)
}

@Test func instructionCacheMaintenanceLineCountRequiresAPowerOfTwoStride() {
  let range = ArmInstructionCacheRange(base: 0x1000, byteCount: 128)
  #expect(range?.maintenanceLineCount(stride: 0) == nil)
  #expect(range?.maintenanceLineCount(stride: 3) == nil)
  #expect(range?.maintenanceLineCount(stride: 16) == 8)
  #expect(range?.maintenanceLineCount(stride: 64) == 2)
  #expect(range?.maintenanceLineCount(stride: 128) == 1)
}
