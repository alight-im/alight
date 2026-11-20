import KCore
import Testing

@Test func kernelAtomicUInt32OperationsUseExactWraparoundAndCompareExchange() {
  let value = KernelAtomicUInt32(0xffff_fffe)
  #expect(value.loadRelaxed() == 0xffff_fffe)
  #expect(value.loadAcquire() == 0xffff_fffe)
  #expect(value.wrappingAddAcquire(3) == (0xffff_fffe, 1))
  #expect(value.loadAcquire() == 1)
  #expect(value.compareExchangeAcquire(expected: 2, desired: 7) == (false, 1))
  #expect(value.loadAcquire() == 1)
  #expect(value.compareExchangeAcquire(expected: 1, desired: 7) == (true, 1))
  #expect(value.exchangeRelease(9) == 7)
  #expect(value.loadRelaxed() == 9)
  value.storeRelaxed(3)
  #expect(value.loadAcquire() == 3)
  value.storeRelease(4)
  #expect(value.loadRelaxed() == 4)
  #expect(value.wrappingAddRelease(1) == (4, 5))
}

@Test func kernelAtomicUInt64OperationsUseExactWraparoundAndCompareExchange() {
  let value = KernelAtomicUInt64(UInt64.max - 1)
  #expect(value.loadRelaxed() == UInt64.max - 1)
  #expect(value.loadAcquire() == UInt64.max - 1)
  #expect(value.wrappingAddAcquire(3) == (UInt64.max - 1, 1))
  #expect(value.loadAcquire() == 1)
  #expect(value.compareExchangeAcquire(expected: 2, desired: 7) == (false, 1))
  #expect(value.compareExchangeAcquire(expected: 1, desired: 7) == (true, 1))
  #expect(value.exchangeRelease(9) == 7)
  #expect(value.loadRelaxed() == 9)
  value.storeRelaxed(3)
  #expect(value.loadAcquire() == 3)
  value.storeRelease(4)
  #expect(value.loadRelaxed() == 4)
  #expect(value.wrappingAddRelease(1) == (4, 5))
}

@Test func kernelAtomicsHaveRawMachineWordLayout() {
  #expect(MemoryLayout<KernelAtomicUInt32>.size == 4)
  #expect(MemoryLayout<KernelAtomicUInt32>.alignment == 4)
  #expect(MemoryLayout<KernelAtomicUInt64>.size == 8)
  #expect(MemoryLayout<KernelAtomicUInt64>.alignment == 8)
}
