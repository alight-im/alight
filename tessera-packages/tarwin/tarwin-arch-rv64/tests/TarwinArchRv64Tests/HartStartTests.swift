import TarwinArchRv64
import Testing

@Test func hsmHartStateAdmissionIsTheArchitecturalZeroThroughSix() {
  #expect(rvHartStateValid(0))
  #expect(rvHartStateValid(1))
  #expect(rvHartStateValid(6))
  #expect(!rvHartStateValid(7))
  // The SBI veneer reports a failed status call as all-ones; that failure
  // word must never decode as a hart state.
  #expect(!rvHartStateValid(.max))
  #expect(RvHartState(raw: 1) == .stopped)
  #expect(RvHartState(raw: 7) == nil)
}

@Test func hartStartInputValidationExcludesBootHartAndBadEntries() {
  #expect(rvHartStartInputValid(hart: 3, bootHart: 0, physicalEntry: 0x8020_0000))
  // A hart can never be started onto itself.
  #expect(!rvHartStartInputValid(hart: 0, bootHart: 0, physicalEntry: 0x8020_0000))
  #expect(!rvHartStartInputValid(hart: 3, bootHart: 3, physicalEntry: 0x8020_0000))
  // HSM enters in S-mode: null, compressed-instruction-misaligned and
  // physically impossible entries fail closed.
  #expect(!rvHartStartInputValid(hart: 3, bootHart: 0, physicalEntry: 0))
  #expect(!rvHartStartInputValid(hart: 3, bootHart: 0, physicalEntry: 0x8020_0002))
  #expect(!rvHartStartInputValid(hart: 3, bootHart: 0, physicalEntry: UInt64(1) << 56))
  // An odd-but-4-aligned entry remains valid: the C extension is baseline,
  // so only the architectural 4-byte veneer alignment is enforced here.
  #expect(rvHartStartInputValid(hart: 3, bootHart: 0, physicalEntry: 0x8020_0004))
}

@Test func secondaryBootBlockValidatesSatpModeAndKernelVirtualFields() {
  let base = rvKernelHalfBase(sv57: false)
  // Sv48 mode 9, ASID 1, nonzero root PPN.
  let satp = (UInt64(9) << 60) | (UInt64(1) << 44) | 0x12345
  #expect(RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  // Bare and wrong-mode roots can never be the kernel's.
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: 0x12345, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: (UInt64(10) << 60) | 0x12345, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  // The null root PPN is refused whatever the mode.
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: UInt64(9) << 60, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  // User-half, misaligned or zero kernel-virtual fields fail closed.
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: 0x4000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: base + 0x10008, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: base + 0x10000, perCPUBase: 0,
    entry: base + 0x30000, expectedVLENB: 32, sv57: false))
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30002, expectedVLENB: 32, sv57: false))
  // vlenb is an architectural power of two; zero defers the uniformity check.
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 48, sv57: false))
  #expect(RvSecondaryBootBlock.valid(
    satpValue: satp, stackTop: base + 0x10000, perCPUBase: base + 0x20000,
    entry: base + 0x30000, expectedVLENB: 0, sv57: false))
}

@Test func secondaryBootBlockSv57UsesTheWiderCanonicalHalf() {
  let base57 = rvKernelHalfBase(sv57: true)
  let satp57 = (UInt64(10) << 60) | 0x12345
  // An address canonical only in the wider Sv57 kernel half is valid there
  // and meaningless under Sv48 mode selection.
  #expect(RvSecondaryBootBlock.valid(
    satpValue: satp57, stackTop: base57 + 0x10000, perCPUBase: base57 + 0x20000,
    entry: base57 + 0x30000, expectedVLENB: 16, sv57: true))
  #expect(!RvSecondaryBootBlock.valid(
    satpValue: (UInt64(9) << 60) | 0x12345, stackTop: base57 + 0x10000, perCPUBase: base57 + 0x20000,
    entry: base57 + 0x30000, expectedVLENB: 16, sv57: true))
}

@Test func secondaryBootBlockRoundTripsThroughPinnedStorage() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 64)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0xaa)
  let base = rvKernelHalfBase(sv57: false)
  let satp = (UInt64(9) << 60) | (UInt64(3) << 44) | 0xabcde
  #expect(RvSecondaryBootBlock.encode(
    into: storage, satpValue: satp, stackTop: base + 0x40000, perCPUBase: base + 0x50000,
    entry: base + 0x60000, expectedVLENB: 64, sv57: false))
  let decoded = RvSecondaryBootBlock.decode(UnsafeRawBufferPointer(storage))
  #expect(decoded?.satpValue == satp)
  #expect(decoded?.stackTop == base + 0x40000)
  #expect(decoded?.perCPUBase == base + 0x50000)
  #expect(decoded?.entry == base + 0x60000)
  #expect(decoded?.vlenb == 64)
  // Qwords beyond the architectural five are zeroed, never stale caller data.
  #expect(storage.load(fromByteOffset: 40, as: UInt64.self) == 0)
  #expect(storage.load(fromByteOffset: 56, as: UInt64.self) == 0)
  // A failed encode is non-mutating: invalid input leaves the bytes intact.
  storage.initializeMemory(as: UInt8.self, repeating: 0x5a)
  #expect(!RvSecondaryBootBlock.encode(
    into: storage, satpValue: 0, stackTop: base + 0x40000, perCPUBase: base + 0x50000,
    entry: base + 0x60000, expectedVLENB: 64, sv57: false))
  #expect(storage.load(fromByteOffset: 0, as: UInt64.self) == 0x5a5a5a5a5a5a5a5a)
  // Undersized storage fails rather than truncating the block.
  let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
  defer { small.deallocate() }
  #expect(!RvSecondaryBootBlock.encode(
    into: small, satpValue: satp, stackTop: base + 0x40000, perCPUBase: base + 0x50000,
    entry: base + 0x60000, expectedVLENB: 64, sv57: false))
  #expect(RvSecondaryBootBlock.decode(UnsafeRawBufferPointer(small)) == nil)
}
