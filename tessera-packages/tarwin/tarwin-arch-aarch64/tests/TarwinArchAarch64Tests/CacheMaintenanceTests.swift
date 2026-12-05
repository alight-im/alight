import TarwinArchAarch64
import Testing

@Test func cacheMaintenanceDiscoversTheDataLineStrideFromCTR() {
  #expect(ArmCacheMaintenanceGeometry.dataLineStride(control: 0) == 4)
  #expect(ArmCacheMaintenanceGeometry.dataLineStride(control: 4 << 16) == 64)
  #expect(ArmCacheMaintenanceGeometry.dataLineStride(control: 6 << 16) == 256)
  #expect(ArmCacheMaintenanceGeometry.dataLineStride(control: 15 << 16) == 131072)
  #expect(ArmCacheMaintenanceGeometry.dataLineStride(control: UInt64.max) == 131072)
}

@Test func cacheMaintenanceCountsEveryTouchedLineAcrossBoundaries() {
  let stride: UInt64 = 64
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x1000, byteCount: 1, stride: stride) == 1)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x103f, byteCount: 2, stride: stride) == 2)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x1040, byteCount: 64, stride: stride) == 1)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x1041, byteCount: 64, stride: stride) == 2)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: UInt64.max, byteCount: 1, stride: stride) == 1)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: UInt64.max, byteCount: 2, stride: stride) == nil)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x1000, byteCount: 0, stride: stride) == nil)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x1000, byteCount: 1, stride: 0) == nil)
  #expect(ArmCacheMaintenanceGeometry.touchedLineCount(base: 0x1000, byteCount: 1, stride: 24) == nil)
}

@Test func cacheMaintenanceLineOperandsAreAlignedAndInAscendingOrder() {
  let stride: UInt64 = 64
  #expect(
    ArmCacheMaintenanceGeometry.touchedLine(base: 0x103f, byteCount: 129, stride: stride, index: 0)
      == 0x1000)
  #expect(
    ArmCacheMaintenanceGeometry.touchedLine(base: 0x103f, byteCount: 129, stride: stride, index: 1)
      == 0x1040)
  #expect(
    ArmCacheMaintenanceGeometry.touchedLine(base: 0x103f, byteCount: 129, stride: stride, index: 2)
      == 0x1080)
  #expect(
    ArmCacheMaintenanceGeometry.touchedLine(base: 0x103f, byteCount: 129, stride: stride, index: 3)
      == nil)
  #expect(
    ArmCacheMaintenanceGeometry.touchedLine(
      base: UInt64.max, byteCount: 1, stride: stride, index: 0) == UInt64.max - 63)
}

@Test func cleanAndFlushAcceptUnalignedNonemptySpans() {
  for operation in [ArmCacheMaintenanceOperation.clean, .flush] {
    #expect(armCacheMaintenanceSpanValid(base: 0x103f, byteCount: 2, stride: 64, operation: operation))
    #expect(!armCacheMaintenanceSpanValid(base: 0x1000, byteCount: 0, stride: 64, operation: operation))
    #expect(
      !armCacheMaintenanceSpanValid(base: UInt64.max, byteCount: 2, stride: 64, operation: operation))
  }
}

@Test func invalidateRequiresWholeLineOwnership() {
  #expect(armCacheMaintenanceSpanValid(base: 0x1000, byteCount: 64, stride: 64, operation: .invalidate))
  #expect(armCacheMaintenanceSpanValid(base: 0x1000, byteCount: 128, stride: 64, operation: .invalidate))
  #expect(
    armCacheMaintenanceSpanValid(base: UInt64.max - 63, byteCount: 64, stride: 64, operation: .invalidate))
  #expect(!armCacheMaintenanceSpanValid(base: 0x1020, byteCount: 64, stride: 64, operation: .invalidate))
  #expect(!armCacheMaintenanceSpanValid(base: 0x1000, byteCount: 65, stride: 64, operation: .invalidate))
  #expect(!armCacheMaintenanceSpanValid(base: 0x1000, byteCount: 0, stride: 64, operation: .invalidate))
  #expect(
    !armCacheMaintenanceSpanValid(
      base: UInt64.max - 63, byteCount: 128, stride: 64, operation: .invalidate))
}
