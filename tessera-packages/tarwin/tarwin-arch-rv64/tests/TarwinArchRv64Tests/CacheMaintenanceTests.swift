import TarwinArchRv64
import Testing

@Test func cacheMaintenanceCountsEveryTouchedBlockAcrossBoundaries() {
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: 0x1000, byteCount: 1) == 1)
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: 0x103f, byteCount: 2) == 2)
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: 0x1040, byteCount: 64) == 1)
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: 0x1041, byteCount: 64) == 2)
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: UInt64.max, byteCount: 1) == 1)
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: UInt64.max, byteCount: 2) == nil)
  #expect(RvCacheBlockMaintenance.touchedBlockCount(base: 0x1000, byteCount: 0) == nil)
}

@Test func cacheMaintenanceBlockOperandsAreAlignedAndInAscendingOrder() {
  #expect(RvCacheBlockMaintenance.touchedBlock(base: 0x103f, byteCount: 129, index: 0) == 0x1000)
  #expect(RvCacheBlockMaintenance.touchedBlock(base: 0x103f, byteCount: 129, index: 1) == 0x1040)
  #expect(RvCacheBlockMaintenance.touchedBlock(base: 0x103f, byteCount: 129, index: 2) == 0x1080)
  #expect(RvCacheBlockMaintenance.touchedBlock(base: 0x103f, byteCount: 129, index: 3) == nil)
  #expect(RvCacheBlockMaintenance.touchedBlock(base: UInt64.max, byteCount: 1, index: 0) == UInt64.max - 63)
}

@Test func cleanAndFlushAcceptUnalignedNonemptySpans() {
  for operation in [RvCacheMaintenanceOperation.clean, .flush] {
    #expect(rvCacheMaintenanceSpanValid(base: 0x103f, byteCount: 2, operation: operation))
    #expect(!rvCacheMaintenanceSpanValid(base: 0x1000, byteCount: 0, operation: operation))
    #expect(!rvCacheMaintenanceSpanValid(base: UInt64.max, byteCount: 2, operation: operation))
  }
}

@Test func invalidateRequiresWholeBlockOwnership() {
  #expect(rvCacheMaintenanceSpanValid(base: 0x1000, byteCount: 64, operation: .invalidate))
  #expect(rvCacheMaintenanceSpanValid(base: 0x1000, byteCount: 128, operation: .invalidate))
  #expect(rvCacheMaintenanceSpanValid(base: UInt64.max - 63, byteCount: 64, operation: .invalidate))
  #expect(!rvCacheMaintenanceSpanValid(base: 0x1020, byteCount: 64, operation: .invalidate))
  #expect(!rvCacheMaintenanceSpanValid(base: 0x1000, byteCount: 65, operation: .invalidate))
  #expect(!rvCacheMaintenanceSpanValid(base: 0x1000, byteCount: 0, operation: .invalidate))
  #expect(!rvCacheMaintenanceSpanValid(base: UInt64.max - 63, byteCount: 128, operation: .invalidate))
}

@Test func cacheBlockZeroRequiresWholeBlockOwnership() {
  #expect(rvCacheBlockZeroSpanValid(base: 0x1000, byteCount: 64))
  #expect(rvCacheBlockZeroSpanValid(base: 0x1000, byteCount: 4096))
  #expect(rvCacheBlockZeroSpanValid(base: UInt64.max - 63, byteCount: 64))
  #expect(!rvCacheBlockZeroSpanValid(base: 0x1001, byteCount: 64))
  #expect(!rvCacheBlockZeroSpanValid(base: 0x1000, byteCount: 63))
  #expect(!rvCacheBlockZeroSpanValid(base: 0x1000, byteCount: 65))
  #expect(!rvCacheBlockZeroSpanValid(base: 0x1000, byteCount: 0))
  #expect(!rvCacheBlockZeroSpanValid(base: UInt64.max - 63, byteCount: 128))
}
