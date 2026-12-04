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
  value.storeSeqCst(6)
  #expect(value.loadSeqCst() == 6)
  value.storeRelease(4)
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
  value.storeSeqCst(6)
  #expect(value.loadSeqCst() == 6)
  value.storeRelease(4)
  #expect(value.wrappingAddRelease(1) == (4, 5))
}

@Test func kernelAtomicBitwiseAndOrderedOperationsAreExact() {
  let value32 = KernelAtomicUInt32(0xf0f0_ff00)
  #expect(value32.bitwiseOrAcqRel(0x0000_00ff) == (0xf0f0_ff00, 0xf0f0_ffff))
  #expect(value32.bitwiseAndAcqRel(0x0fff_0ff0) == (0xf0f0_ffff, 0x00f0_0ff0))
  #expect(value32.bitwiseXorAcqRel(0x00ff_00ff) == (0x00f0_0ff0, 0x000f_0f0f))
  #expect(value32.wrappingSubAcqRel(0x000f_0f10) == (0x000f_0f0f, 0xffff_ffff))
  #expect(value32.compareExchangeAcqRel(expected: 0xffff_ffff, desired: 3) == (true, 0xffff_ffff))
  #expect(value32.compareExchangeSeqCst(expected: 4, desired: 5) == (false, 3))
  #expect(value32.compareExchangeSeqCst(expected: 3, desired: 5) == (true, 3))
  #expect(value32.exchangeSeqCst(UInt32.max) == 5)
  #expect(value32.wrappingAddSeqCst(2) == (UInt32.max, 1))
  #expect(value32.loadRelaxed() == 1)

  let value64 = KernelAtomicUInt64(0xf0f0_ff00_0000_0000)
  #expect(value64.bitwiseOrAcqRel(0x0000_00ff_ffff_ffff) == (0xf0f0_ff00_0000_0000, 0xf0f0_ffff_ffff_ffff))
  #expect(value64.bitwiseAndAcqRel(0x0fff_0ff0_00ff_00ff) == (0xf0f0_ffff_ffff_ffff, 0x00f0_0ff0_00ff_00ff))
  #expect(value64.bitwiseXorAcqRel(0x00ff_00ff_0f0f_0f0f) == (0x00f0_0ff0_00ff_00ff, 0x000f_0f0f_0ff0_0ff0))
  #expect(value64.wrappingSubAcqRel(0x000f_0f0f_0ff0_0ff1) == (0x000f_0f0f_0ff0_0ff0, UInt64.max))
  #expect(value64.compareExchangeAcqRel(expected: UInt64.max, desired: 3) == (true, UInt64.max))
  #expect(value64.compareExchangeSeqCst(expected: 3, desired: 5) == (true, 3))
  #expect(value64.loadRelaxed() == 5)
}

@Test func kernelAtomicsHaveRawMachineWordLayout() {
  #expect(MemoryLayout<KernelAtomicUInt32>.size == 4)
  #expect(MemoryLayout<KernelAtomicUInt32>.alignment == 4)
  #expect(MemoryLayout<KernelAtomicUInt64>.size == 8)
  #expect(MemoryLayout<KernelAtomicUInt64>.alignment == 8)
  #expect(MemoryLayout<KernelAtomicRawPointer>.size == 8)
  #expect(MemoryLayout<KernelAtomicRawPointer>.alignment == 8)
}

@Test func standaloneMemoryFencesPreserveAtomicPublication() {
  let payload = KernelAtomicUInt64(0)
  let published = KernelAtomicUInt64(0)

  payload.storeRelaxed(0x5a17_c0de)
  kernelMemoryFenceRelease()
  published.storeRelaxed(1)
  #expect(published.loadRelaxed() == 1)
  kernelMemoryFenceAcquire()
  #expect(payload.loadRelaxed() == 0x5a17_c0de)

  payload.storeRelaxed(0)
  kernelMemoryFenceAcqRel()
  payload.storeSeqCst(0x5a17_c0df)
  kernelMemoryFenceSeqCst()
  #expect(payload.loadSeqCst() == 0x5a17_c0df)
}

@Test func kernelAtomicRawPointerOperationsPreserveExactPointerValues() {
  var byte: UInt64 = 0
  let first = withUnsafeMutablePointer(to: &byte) { UnsafeMutableRawPointer($0) }
  var other: UInt64 = 0
  let second = withUnsafeMutablePointer(to: &other) { UnsafeMutableRawPointer($0) }

  let slot = KernelAtomicRawPointer()
  #expect(slot.loadAcquire() == nil)
  slot.storeRelease(first)
  #expect(slot.loadRelaxed() == first)
  #expect(slot.compareExchangeAcquire(expected: second, desired: nil) == (false, first))
  #expect(slot.compareExchangeAcquire(expected: first, desired: second) == (true, first))
  #expect(slot.exchangeRelease(nil) == second)
  #expect(slot.loadAcquire() == nil)
  #expect(slot.compareExchangeAcqRel(expected: nil, desired: first) == (true, nil))
  #expect(slot.compareExchangeSeqCst(expected: first, desired: nil) == (true, first))
  #expect(slot.loadRelaxed() == nil)
}
