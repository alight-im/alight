import Testing
import TarwinArchX64

@Test func x64ProcessorIdentityUsesArchitecturalFamilyAndModelDecode() {
  // GenuineIntel, display family 6, display model 0xa5, stepping 3.
  let leaf1 = UInt32(0x000a_0000 | (6 << 8) | (5 << 4) | 3)
  let identity = X64ProcessorIdentity(
    cpuid0EBX: 0x756e_6547, cpuid0ECX: 0x6c65_746e, cpuid0EDX: 0x4965_6e69,
    cpuid1EAX: leaf1)
  #expect(identity.vendorEBX == 0x756e_6547)
  #expect(identity.vendorECX == 0x6c65_746e)
  #expect(identity.vendorEDX == 0x4965_6e69)
  #expect(identity.family == 6)
  #expect(identity.model == 0xa5)
  #expect(identity.stepping == 3)
}

@Test func x64ProcessorIdentityExtendsFamilyOnlyForFamilyF() {
  let extended = X64ProcessorIdentity(
    cpuid0EBX: 0x6874_7541, cpuid0ECX: 0x444d_4163, cpuid0EDX: 0x6974_6e65,
    cpuid1EAX: UInt32((2 << 20) | (0xf << 8) | (7 << 4) | 1))
  #expect(extended.family == 0x11)
  #expect(extended.model == 7)
  #expect(extended.stepping == 1)

  // Outside families 6 and f the extended-model field does not alter the
  // display model, and extended family does not alter the display family.
  let plain = X64ProcessorIdentity(
    cpuid0EBX: 0, cpuid0ECX: 0, cpuid0EDX: 0,
    cpuid1EAX: UInt32((2 << 20) | (9 << 16) | (5 << 8) | (3 << 4)))
  #expect(plain.family == 5)
  #expect(plain.model == 3)
}

@Test func x64ProcessorIdentityReadsTheFixedCpuidSnapshot() {
  var snapshot = [UInt64](repeating: 0, count: 32)
  snapshot[0] = 13
  snapshot[1] = 0x756e_6547
  snapshot[2] = 0x6c65_746e
  snapshot[3] = 0x4965_6e69
  snapshot[8] = UInt64(0x000a_0000 | (6 << 8) | (5 << 4) | 3)
  let identity = snapshot.withUnsafeBufferPointer { X64ProcessorIdentity(snapshot: $0) }
  #expect(identity?.family == 6)
  #expect(identity?.model == 0xa5)
  #expect(identity?.stepping == 3)

  snapshot[0] = 0
  #expect(snapshot.withUnsafeBufferPointer { X64ProcessorIdentity(snapshot: $0) } == nil)
  snapshot[0] = 13
  snapshot[8] = UInt64(1) << 32
  #expect(snapshot.withUnsafeBufferPointer { X64ProcessorIdentity(snapshot: $0) } == nil)
  snapshot[8] = 0
  snapshot[0] = UInt64(1) << 32
  #expect(snapshot.withUnsafeBufferPointer { X64ProcessorIdentity(snapshot: $0) } == nil)
  snapshot[0] = 13
  let truncated = Array(snapshot.prefix(11))
  #expect(truncated.withUnsafeBufferPointer { X64ProcessorIdentity(snapshot: $0) } == nil)
}
