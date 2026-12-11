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

@Test func kernelAtomicUInt32OrderingFormsProduceTheSameStateTransition() {
  let value = KernelAtomicUInt32(0xf0f0_0000)
  #expect(value.exchangeRelaxed(7) == 0xf0f0_0000)
  #expect(value.exchangeAcquire(8) == 7)
  #expect(value.exchangeAcqRel(9) == 8)
  #expect(value.compareExchangeRelaxed(expected: 8, desired: 10) == (false, 9))
  #expect(value.compareExchangeRelaxed(expected: 9, desired: 10) == (true, 9))
  #expect(value.compareExchangeRelease(expected: 10, desired: 0xf0f0_ff00) == (true, 10))

  #expect(value.wrappingAddRelaxed(0xff) == (0xf0f0_ff00, 0xf0f0_ffff))
  #expect(value.wrappingAddAcqRel(2) == (0xf0f0_ffff, 0xf0f1_0001))
  #expect(value.wrappingSubRelaxed(2) == (0xf0f1_0001, 0xf0f0_ffff))
  #expect(value.wrappingSubAcquire(0xff) == (0xf0f0_ffff, 0xf0f0_ff00))
  #expect(value.wrappingSubRelease(1) == (0xf0f0_ff00, 0xf0f0_feff))
  #expect(value.wrappingSubSeqCst(0xff) == (0xf0f0_feff, 0xf0f0_fe00))

  #expect(value.bitwiseAndRelaxed(0xffff_ff0f) == (0xf0f0_fe00, 0xf0f0_fe00))
  #expect(value.bitwiseAndAcquire(0xffff_fff0) == (0xf0f0_fe00, 0xf0f0_fe00))
  #expect(value.bitwiseAndRelease(0xffff_ff00) == (0xf0f0_fe00, 0xf0f0_fe00))
  #expect(value.bitwiseAndSeqCst(0xffff_fe00) == (0xf0f0_fe00, 0xf0f0_fe00))
  #expect(value.bitwiseOrRelaxed(0x0000_00ff) == (0xf0f0_fe00, 0xf0f0_feff))
  #expect(value.bitwiseOrAcquire(0x0000_0100) == (0xf0f0_feff, 0xf0f0_ffff))
  #expect(value.bitwiseOrRelease(0) == (0xf0f0_ffff, 0xf0f0_ffff))
  #expect(value.bitwiseOrSeqCst(0) == (0xf0f0_ffff, 0xf0f0_ffff))
  #expect(value.bitwiseXorRelaxed(0x0000_00ff) == (0xf0f0_ffff, 0xf0f0_ff00))
  #expect(value.bitwiseXorAcquire(0x0000_ff00) == (0xf0f0_ff00, 0xf0f0_0000))
  #expect(value.bitwiseXorRelease(0x00f0_0000) == (0xf0f0_0000, 0xf000_0000))
  #expect(value.bitwiseXorSeqCst(0xf000_0000) == (0xf000_0000, 0))
  #expect(value.loadRelaxed() == 0)
}

@Test func kernelAtomicUInt64OrderingFormsProduceTheSameStateTransition() {
  let value = KernelAtomicUInt64(0xf0f0_0000_0000_0000)
  #expect(value.exchangeRelaxed(7) == 0xf0f0_0000_0000_0000)
  #expect(value.exchangeAcquire(8) == 7)
  #expect(value.exchangeAcqRel(9) == 8)
  #expect(value.compareExchangeRelaxed(expected: 8, desired: 10) == (false, 9))
  #expect(value.compareExchangeRelaxed(expected: 9, desired: 10) == (true, 9))
  #expect(value.compareExchangeRelease(expected: 10, desired: 0xf0f0_ff00_0000_0000) == (true, 10))

  #expect(value.wrappingAddRelaxed(0xffff_ffff) == (0xf0f0_ff00_0000_0000, 0xf0f0_ff00_ffff_ffff))
  #expect(value.wrappingAddAcqRel(2) == (0xf0f0_ff00_ffff_ffff, 0xf0f0_ff01_0000_0001))
  #expect(value.wrappingSubRelaxed(2) == (0xf0f0_ff01_0000_0001, 0xf0f0_ff00_ffff_ffff))
  #expect(value.wrappingSubAcquire(0xffff_ffff) == (0xf0f0_ff00_ffff_ffff, 0xf0f0_ff00_0000_0000))
  #expect(value.wrappingSubRelease(1) == (0xf0f0_ff00_0000_0000, 0xf0f0_ff00_0000_0000 - 1))
  #expect(value.wrappingSubSeqCst(0xffff_fffe) == (0xf0f0_ff00_0000_0000 - 1, 0xf0f0_feff_0000_0001))

  value.storeRelaxed(1)
  #expect(value.bitwiseAndRelaxed(0xffff_ffff_ffff_ff0f) == (1, 1))
  #expect(value.bitwiseAndAcquire(0xffff_ffff_ffff_fff0) == (1, 0))
  #expect(value.bitwiseAndRelease(0) == (0, 0))
  #expect(value.bitwiseAndSeqCst(0) == (0, 0))
  #expect(value.bitwiseOrRelaxed(0x0000_0000_0000_00ff) == (0, 0xff))
  #expect(value.bitwiseOrAcquire(0x0000_0000_0000_0100) == (0xff, 0x1ff))
  #expect(value.bitwiseOrRelease(0) == (0x1ff, 0x1ff))
  #expect(value.bitwiseOrSeqCst(0) == (0x1ff, 0x1ff))
  #expect(value.bitwiseXorRelaxed(0x0000_0000_0000_00ff) == (0x1ff, 0x100))
  #expect(value.bitwiseXorAcquire(0x0000_0000_0000_ff00) == (0x100, 0xfe00))
  #expect(value.bitwiseXorRelease(0x0000_0000_00ff_0000) == (0xfe00, 0xfffe00))
  #expect(value.bitwiseXorSeqCst(0xfffe00) == (0xfffe00, 0))
  #expect(value.loadRelaxed() == 0)
}

@Test func kernelAtomicRawPointerOrderingFormsPreserveExactPointerValues() {
  var firstByte: UInt64 = 0
  let first = withUnsafeMutablePointer(to: &firstByte) { UnsafeMutableRawPointer($0) }
  var secondByte: UInt64 = 0
  let second = withUnsafeMutablePointer(to: &secondByte) { UnsafeMutableRawPointer($0) }

  let slot = KernelAtomicRawPointer()
  #expect(slot.compareExchangeRelaxed(expected: second, desired: first) == (false, nil))
  #expect(slot.compareExchangeRelaxed(expected: nil, desired: first) == (true, nil))
  #expect(slot.compareExchangeRelease(expected: first, desired: second) == (true, first))
  #expect(slot.loadSeqCst() == second)
  slot.storeSeqCst(first)
  #expect(slot.exchangeRelaxed(second) == first)
  #expect(slot.exchangeAcquire(first) == second)
  #expect(slot.exchangeSeqCst(nil) == first)
  #expect(slot.loadRelaxed() == nil)
}

@Test func kernelAtomicRawPointerArithmeticAndBitwiseFormsUpdateAddressBits() {
  func pointer(_ bits: UInt64) -> UnsafeMutableRawPointer? {
    UnsafeMutableRawPointer(bitPattern: UInt(bits))
  }

  let slot = KernelAtomicRawPointer()
  #expect(slot.wrappingAddRelaxed(0x1000) == (nil, pointer(0x1000)))
  #expect(slot.wrappingAddAcquire(0x00ff) == (pointer(0x1000), pointer(0x10ff)))
  #expect(slot.wrappingAddRelease(1) == (pointer(0x10ff), pointer(0x1100)))
  #expect(slot.wrappingAddAcqRel(0xffff_ffff_ffff_ff00) == (pointer(0x1100), pointer(0x1000)))
  #expect(slot.wrappingAddSeqCst(0) == (pointer(0x1000), pointer(0x1000)))

  #expect(slot.wrappingSubRelaxed(0x1000) == (pointer(0x1000), nil))
  #expect(slot.wrappingSubAcquire(UInt64.max) == (nil, pointer(1)))
  #expect(slot.wrappingSubRelease(0) == (pointer(1), pointer(1)))
  #expect(slot.wrappingSubAcqRel(1) == (pointer(1), nil))
  #expect(slot.wrappingSubSeqCst(UInt64.max) == (nil, pointer(1)))

  #expect(slot.bitwiseOrRelaxed(0x10f0) == (pointer(1), pointer(0x10f1)))
  #expect(slot.bitwiseOrAcquire(0x000f) == (pointer(0x10f1), pointer(0x10ff)))
  #expect(slot.bitwiseOrRelease(0) == (pointer(0x10ff), pointer(0x10ff)))
  #expect(slot.bitwiseOrAcqRel(0) == (pointer(0x10ff), pointer(0x10ff)))
  #expect(slot.bitwiseOrSeqCst(0) == (pointer(0x10ff), pointer(0x10ff)))

  #expect(slot.bitwiseAndRelaxed(0xffff_ffff_ffff_ff0f) == (pointer(0x10ff), pointer(0x100f)))
  #expect(slot.bitwiseAndAcquire(0xffff_ffff_ffff_fff0) == (pointer(0x100f), pointer(0x1000)))
  #expect(slot.bitwiseAndRelease(0xffff_ffff_ffff_ffff) == (pointer(0x1000), pointer(0x1000)))
  #expect(slot.bitwiseAndAcqRel(0xffff_ffff_ffff_fffe) == (pointer(0x1000), pointer(0x1000)))
  #expect(slot.bitwiseAndSeqCst(0xffff_ffff_ffff_0fff) == (pointer(0x1000), pointer(0)))

  #expect(slot.bitwiseXorRelaxed(0x1000) == (nil, pointer(0x1000)))
  #expect(slot.bitwiseXorAcquire(0x00ff) == (pointer(0x1000), pointer(0x10ff)))
  #expect(slot.bitwiseXorRelease(0x00ff) == (pointer(0x10ff), pointer(0x1000)))
  #expect(slot.bitwiseXorAcqRel(0x1000) == (pointer(0x1000), nil))
  #expect(slot.bitwiseXorSeqCst(1) == (nil, pointer(1)))
  #expect(slot.loadRelaxed() == pointer(1))
}

